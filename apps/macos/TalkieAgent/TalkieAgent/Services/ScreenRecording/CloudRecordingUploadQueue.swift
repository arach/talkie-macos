//
//  CloudRecordingUploadQueue.swift
//  TalkieAgent
//
//  Durable, account-mediated upload queue for completed recording segments.
//  Staged files remain local until the Talkie service verifies exact lengths.
//

import Foundation
import TalkieKit

private let cloudQueueLog = Log(.sync)

struct CloudRecordingCaptureFile: Sendable {
    let role: CloudRecordingPendingFile.Role
    let url: URL
    let timelineStartMs: Int
    let contentType: String

    init(
        role: CloudRecordingPendingFile.Role,
        url: URL,
        timelineStartMs: Int = 0,
        contentType: String = "video/mp4"
    ) {
        self.role = role
        self.url = url
        self.timelineStartMs = max(0, timelineStartMs)
        self.contentType = contentType
    }
}

struct CloudRecordingPendingFile: Codable, Sendable, Equatable {
    enum Role: String, Codable, Sendable {
        case screen
        case camera
    }

    let role: Role
    let localPath: String
    let byteCount: Int64
    let timelineStartMs: Int?
    let contentType: String

    var localURL: URL { URL(filePath: localPath) }
}

struct CloudRecordingPendingSegment: Codable, Sendable, Equatable, Identifiable {
    var id: String { "\(localSessionID.uuidString.lowercased())-\(segmentIndex)" }

    let localSessionID: UUID
    let sessionStartedAt: Date
    let segmentIndex: Int
    let startMs: Int
    let durationMs: Int
    let files: [CloudRecordingPendingFile]
    let enqueuedAt: Date
}

struct CloudRecordingUploadReport: Sendable, Equatable {
    let verifiedSegmentCount: Int
    let finishedSessionCount: Int
    let lastVerifiedAt: Date?
}

private struct CloudRecordingQueuedSession: Codable, Sendable, Equatable {
    let localSessionID: UUID
    let startedAt: Date
    var serviceSessionID: String?
    var finishRequested: Bool
    var verifiedSegmentIndexes: [Int]

    init(
        localSessionID: UUID,
        startedAt: Date,
        serviceSessionID: String?,
        finishRequested: Bool,
        verifiedSegmentIndexes: [Int] = []
    ) {
        self.localSessionID = localSessionID
        self.startedAt = startedAt
        self.serviceSessionID = serviceSessionID
        self.finishRequested = finishRequested
        self.verifiedSegmentIndexes = verifiedSegmentIndexes
    }

    private enum CodingKeys: String, CodingKey {
        case localSessionID
        case startedAt
        case serviceSessionID
        case finishRequested
        case verifiedSegmentIndexes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        localSessionID = try container.decode(UUID.self, forKey: .localSessionID)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        serviceSessionID = try container.decodeIfPresent(String.self, forKey: .serviceSessionID)
        finishRequested = try container.decode(Bool.self, forKey: .finishRequested)
        verifiedSegmentIndexes = try container.decodeIfPresent(
            [Int].self,
            forKey: .verifiedSegmentIndexes
        ) ?? []
    }
}

private struct CloudRecordingQueueState: Codable, Sendable, Equatable {
    var sessions: [CloudRecordingQueuedSession] = []
    var segments: [CloudRecordingPendingSegment] = []
}

actor CloudRecordingUploadQueue {
    private var state: CloudRecordingQueueState
    private var isProcessing = false
    private let rootDirectory: URL
    private let stateURL: URL

    init(rootDirectory: URL? = nil) {
        let root = rootDirectory ?? TalkieEnvironment.current
            .componentAppSupportDirectory(named: "TalkieAgent")
            .appending(path: "CloudRecordingRetry", directoryHint: .isDirectory)
        self.rootDirectory = root
        self.stateURL = root.appending(path: "queue.json")
        self.state = Self.loadState(from: self.stateURL)
    }

    var pendingSegmentCount: Int { state.segments.count }

    var hasFinishRequests: Bool {
        state.sessions.contains(where: \.finishRequested)
    }

    func stageAndEnqueue(
        localSessionID: UUID,
        sessionStartedAt: Date,
        segmentIndex: Int,
        startMs: Int,
        durationMs: Int,
        files: [CloudRecordingCaptureFile]
    ) throws {
        guard segmentIndex >= 0, startMs >= 0, durationMs > 0 else {
            throw CloudRecordingQueueError.invalidSegment
        }
        guard !files.isEmpty,
              files.contains(where: { $0.role == .screen }),
              Set(files.map(\.role)).count == files.count else {
            throw CloudRecordingQueueError.invalidFiles
        }
        if state.segments.contains(where: {
            $0.localSessionID == localSessionID && $0.segmentIndex == segmentIndex
        }) {
            return
        }
        if state.sessions.first(where: { $0.localSessionID == localSessionID })?
            .verifiedSegmentIndexes.contains(segmentIndex) == true {
            return
        }
        let previousState = state

        let segmentDirectory = rootDirectory
            .appending(path: localSessionID.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: String(format: "segment-%04d", segmentIndex), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: segmentDirectory, withIntermediateDirectories: true)

        do {
            let stagedFiles = try files.map { file in
                guard FileManager.default.fileExists(atPath: file.url.path) else {
                    throw CloudRecordingQueueError.missingSource(file.url.lastPathComponent)
                }
                let pathExtension = file.url.pathExtension.isEmpty ? "mp4" : file.url.pathExtension
                let destination = segmentDirectory.appending(path: "\(file.role.rawValue).\(pathExtension)")
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: file.url, to: destination)
                let values = try destination.resourceValues(forKeys: [.fileSizeKey])
                let byteCount = Int64(values.fileSize ?? 0)
                guard byteCount > 0 else { throw CloudRecordingQueueError.emptyFile }
                return CloudRecordingPendingFile(
                    role: file.role,
                    localPath: destination.path,
                    byteCount: byteCount,
                    timelineStartMs: file.timelineStartMs,
                    contentType: file.contentType
                )
            }

            upsertSession(localSessionID: localSessionID, startedAt: sessionStartedAt)
            state.segments.append(CloudRecordingPendingSegment(
                localSessionID: localSessionID,
                sessionStartedAt: sessionStartedAt,
                segmentIndex: segmentIndex,
                startMs: startMs,
                durationMs: durationMs,
                files: stagedFiles,
                enqueuedAt: Date()
            ))
            state.segments.sort(by: Self.segmentOrder)
            try saveState()
            cloudQueueLog.info(
                "Cloud Recording segment staged",
                detail: "session=\(localSessionID.uuidString.prefix(8)) index=\(segmentIndex) files=\(stagedFiles.count)"
            )
        } catch {
            state = previousState
            try? FileManager.default.removeItem(at: segmentDirectory)
            throw error
        }
    }

    func requestSessionFinish(localSessionID: UUID, startedAt: Date) throws {
        upsertSession(localSessionID: localSessionID, startedAt: startedAt)
        guard let index = state.sessions.firstIndex(where: { $0.localSessionID == localSessionID }) else {
            return
        }
        state.sessions[index].finishRequested = true
        try saveState()
    }

    func processPending(using client: CloudRecordingAPIClient) async throws -> CloudRecordingUploadReport {
        guard !isProcessing else {
            return CloudRecordingUploadReport(
                verifiedSegmentCount: 0,
                finishedSessionCount: 0,
                lastVerifiedAt: nil
            )
        }
        isProcessing = true
        defer { isProcessing = false }

        var verifiedCount = 0
        var finishedCount = 0
        var lastVerifiedAt: Date?

        while let segment = state.segments.sorted(by: Self.segmentOrder).first {
            let serviceSessionID = try await ensureServiceSession(
                localSessionID: segment.localSessionID,
                startedAt: segment.sessionStartedAt,
                client: client
            )
            let declaration = try await client.declareSegment(
                sessionID: serviceSessionID,
                segmentIndex: segment.segmentIndex,
                startMs: segment.startMs,
                durationMs: segment.durationMs,
                files: segment.files
            )
            for file in segment.files {
                let remoteObject = declaration.objects.first(where: {
                    $0.id == file.role.rawValue
                })
                if remoteObject?.verificationStatus == .verified {
                    continue
                }
                guard let grant = declaration.uploads.first(where: {
                    $0.objectID == file.role.rawValue
                }) else {
                    throw CloudRecordingQueueError.missingUploadGrant(file.role.rawValue)
                }
                try await client.upload(file, using: grant)
            }
            try await client.completeSegment(
                sessionID: serviceSessionID,
                segmentIndex: segment.segmentIndex
            )

            let verifiedAt = Date()
            verifiedCount += 1
            lastVerifiedAt = verifiedAt
            let previousState = state
            state.segments.removeAll { $0.id == segment.id }
            if let sessionIndex = state.sessions.firstIndex(where: {
                $0.localSessionID == segment.localSessionID
            }), !state.sessions[sessionIndex].verifiedSegmentIndexes.contains(segment.segmentIndex) {
                state.sessions[sessionIndex].verifiedSegmentIndexes.append(segment.segmentIndex)
                state.sessions[sessionIndex].verifiedSegmentIndexes.sort()
            }
            do {
                try saveState()
            } catch {
                state = previousState
                throw error
            }
            removeStagedFiles(for: segment)
            cloudQueueLog.info(
                "Cloud Recording segment verified",
                detail: "session=\(segment.localSessionID.uuidString.prefix(8)) index=\(segment.segmentIndex)"
            )
        }

        for session in state.sessions where session.finishRequested {
            guard !state.segments.contains(where: { $0.localSessionID == session.localSessionID }) else {
                continue
            }
            let serviceSessionID = try await ensureServiceSession(
                localSessionID: session.localSessionID,
                startedAt: session.startedAt,
                client: client
            )
            try await client.finishSession(sessionID: serviceSessionID)
            state.sessions.removeAll { $0.localSessionID == session.localSessionID }
            finishedCount += 1
            try saveState()
            removeEmptySessionDirectory(localSessionID: session.localSessionID)
        }

        return CloudRecordingUploadReport(
            verifiedSegmentCount: verifiedCount,
            finishedSessionCount: finishedCount,
            lastVerifiedAt: lastVerifiedAt
        )
    }

    private func ensureServiceSession(
        localSessionID: UUID,
        startedAt: Date,
        client: CloudRecordingAPIClient
    ) async throws -> String {
        upsertSession(localSessionID: localSessionID, startedAt: startedAt)
        guard let index = state.sessions.firstIndex(where: { $0.localSessionID == localSessionID }) else {
            throw CloudRecordingQueueError.missingSession
        }
        if let id = state.sessions[index].serviceSessionID {
            return id
        }

        let session = try await client.createSession(
            localSessionID: localSessionID,
            startedAt: startedAt
        )
        state.sessions[index].serviceSessionID = session.id
        try saveState()
        return session.id
    }

    private func upsertSession(localSessionID: UUID, startedAt: Date) {
        guard !state.sessions.contains(where: { $0.localSessionID == localSessionID }) else {
            return
        }
        state.sessions.append(CloudRecordingQueuedSession(
            localSessionID: localSessionID,
            startedAt: startedAt,
            serviceSessionID: nil,
            finishRequested: false,
            verifiedSegmentIndexes: []
        ))
    }

    private func saveState() throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
    }

    private static func loadState(from stateURL: URL) -> CloudRecordingQueueState {
        guard let data = try? Data(contentsOf: stateURL) else { return CloudRecordingQueueState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(CloudRecordingQueueState.self, from: data)
        } catch {
            cloudQueueLog.error("Cloud Recording retry state could not be decoded: \(error.localizedDescription)")
            return CloudRecordingQueueState()
        }
    }

    private static func segmentOrder(
        _ left: CloudRecordingPendingSegment,
        _ right: CloudRecordingPendingSegment
    ) -> Bool {
        if left.sessionStartedAt != right.sessionStartedAt {
            return left.sessionStartedAt < right.sessionStartedAt
        }
        if left.localSessionID != right.localSessionID {
            return left.localSessionID.uuidString < right.localSessionID.uuidString
        }
        return left.segmentIndex < right.segmentIndex
    }

    private func removeStagedFiles(for segment: CloudRecordingPendingSegment) {
        guard let directory = segment.files.first?.localURL.deletingLastPathComponent() else { return }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            cloudQueueLog.warning(
                "Verified Cloud Recording staging files could not be removed: \(error.localizedDescription)"
            )
        }
    }

    private func removeEmptySessionDirectory(localSessionID: UUID) {
        let directory = rootDirectory.appending(
            path: localSessionID.uuidString.lowercased(),
            directoryHint: .isDirectory
        )
        guard (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true else {
            return
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

enum CloudRecordingQueueError: LocalizedError {
    case invalidSegment
    case invalidFiles
    case missingSource(String)
    case emptyFile
    case missingUploadGrant(String)
    case missingSession

    var errorDescription: String? {
        switch self {
        case .invalidSegment:
            return "Cloud Recording received invalid segment timing."
        case .invalidFiles:
            return "Cloud Recording requires one screen file and at most one camera file."
        case .missingSource(let filename):
            return "Cloud Recording source is missing: \(filename)."
        case .emptyFile:
            return "Cloud Recording cannot upload an empty video."
        case .missingUploadGrant(let role):
            return "Talkie did not issue an upload grant for the \(role) source."
        case .missingSession:
            return "Cloud Recording retry state is missing its session."
        }
    }
}
