//
//  CloudRecordingPostCaptureSegmenter.swift
//  TalkieAgent
//
//  Produces synchronized, independently retryable screen/camera objects from
//  a completed local capture without putting cloud availability on the capture
//  critical path.
//

@preconcurrency import AVFoundation
import Foundation
import TalkieKit

private let cloudSegmenterLog = Log(.sync)

struct CloudRecordingPostCaptureSource: Sendable {
    let role: CloudRecordingPendingFile.Role
    let url: URL
    let timelineStartMs: Int
}

actor CloudRecordingPostCaptureSegmenter {
    static let shared = CloudRecordingPostCaptureSegmenter()

    func stage(
        localSessionID: UUID,
        startedAt: Date,
        durationMs: Int,
        sources: [CloudRecordingPostCaptureSource]
    ) async {
        guard durationMs > 0,
              sources.contains(where: { $0.role == .screen }) else {
            return
        }

        let exportDirectory = FileManager.default.temporaryDirectory
            .appending(path: "TalkieCloudRecordingSegments", directoryHint: .isDirectory)
            .appending(path: localSessionID.uuidString.lowercased(), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exportDirectory) }

        let targetDurationMs = Int(CloudRecordingPolicy.segmentDurationSeconds * 1000)
        let segmentCount = max(1, Int(ceil(Double(durationMs) / Double(targetDurationMs))))

        do {
            for segmentIndex in 0..<segmentCount {
                let startMs = segmentIndex * targetDurationMs
                let segmentDurationMs = min(targetDurationMs, durationMs - startMs)
                let files = try await captureFiles(
                    sources: sources,
                    segmentIndex: segmentIndex,
                    segmentCount: segmentCount,
                    timelineStartMs: startMs,
                    durationMs: segmentDurationMs,
                    exportDirectory: exportDirectory
                )
                await CloudRecordingManager.shared.enqueueSegment(
                    localSessionID: localSessionID,
                    sessionStartedAt: startedAt,
                    segmentIndex: segmentIndex,
                    startMs: startMs,
                    durationMs: segmentDurationMs,
                    files: files
                )
            }

            await CloudRecordingManager.shared.finishSession(
                localSessionID: localSessionID,
                startedAt: startedAt
            )
            cloudSegmenterLog.info(
                "Cloud Recording capture staged",
                detail: "session=\(localSessionID.uuidString.prefix(8)) segments=\(segmentCount)"
            )
        } catch {
            await CloudRecordingManager.shared.reportUploadFailure(error)
            cloudSegmenterLog.error(
                "Cloud Recording segment export failed: \(error.localizedDescription)",
                detail: "session=\(localSessionID.uuidString.prefix(8))"
            )
        }
    }

    private func captureFiles(
        sources: [CloudRecordingPostCaptureSource],
        segmentIndex: Int,
        segmentCount: Int,
        timelineStartMs: Int,
        durationMs: Int,
        exportDirectory: URL
    ) async throws -> [CloudRecordingCaptureFile] {
        var files: [CloudRecordingCaptureFile] = []
        for source in sources.sorted(by: { $0.role.rawValue < $1.role.rawValue }) {
            let sourceRelativeStartMs = timelineStartMs - source.timelineStartMs
            let clippedStartMs = max(0, sourceRelativeStartMs)
            let leadingGapMs = max(0, -sourceRelativeStartMs)
            let clippedDurationMs = durationMs - leadingGapMs
            guard clippedDurationMs > 0 else { continue }

            if segmentCount == 1, clippedStartMs == 0, leadingGapMs == 0 {
                files.append(CloudRecordingCaptureFile(
                    role: source.role,
                    url: source.url,
                    timelineStartMs: timelineStartMs
                ))
                continue
            }

            let destination = exportDirectory.appending(
                path: String(format: "%04d-%@.mp4", segmentIndex, source.role.rawValue)
            )
            try await export(
                sourceURL: source.url,
                destinationURL: destination,
                startMs: clippedStartMs,
                durationMs: clippedDurationMs
            )
            files.append(CloudRecordingCaptureFile(
                role: source.role,
                url: destination,
                timelineStartMs: timelineStartMs + leadingGapMs
            ))
        }

        guard files.contains(where: { $0.role == .screen }) else {
            throw CloudRecordingPostCaptureError.missingScreenSegment
        }
        return files
    }

    private func export(
        sourceURL: URL,
        destinationURL: URL,
        startMs: Int,
        durationMs: Int
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let assetDuration = try await asset.load(.duration)
        let requestedStart = CMTime(value: CMTimeValue(startMs), timescale: 1_000)
        guard CMTimeCompare(requestedStart, assetDuration) < 0 else {
            throw CloudRecordingPostCaptureError.sourceTooShort(sourceURL.lastPathComponent)
        }
        let remaining = CMTimeSubtract(assetDuration, requestedStart)
        let requestedDuration = CMTime(value: CMTimeValue(durationMs), timescale: 1_000)
        let exportDuration = CMTimeMinimum(remaining, requestedDuration)
        guard CMTimeCompare(exportDuration, .zero) > 0 else {
            throw CloudRecordingPostCaptureError.sourceTooShort(sourceURL.lastPathComponent)
        }

        guard let exporter = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw CloudRecordingPostCaptureError.cannotCreateExporter
        }
        exporter.timeRange = CMTimeRange(start: requestedStart, duration: exportDuration)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        try await exporter.export(to: destinationURL, as: .mp4)
    }
}

enum CloudRecordingPostCaptureError: LocalizedError {
    case missingScreenSegment
    case sourceTooShort(String)
    case cannotCreateExporter

    var errorDescription: String? {
        switch self {
        case .missingScreenSegment:
            return "Cloud Recording could not create the required screen segment."
        case .sourceTooShort(let filename):
            return "Cloud Recording source ended before its segment: \(filename)."
        case .cannotCreateExporter:
            return "Cloud Recording could not create a video segment exporter."
        }
    }
}
