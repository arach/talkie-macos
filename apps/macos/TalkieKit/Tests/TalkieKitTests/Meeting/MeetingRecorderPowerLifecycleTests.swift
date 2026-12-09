import Foundation
import XCTest
@testable import TalkieKit

final class MeetingRecorderPowerLifecycleTests: XCTestCase {
    func testBootIdentifierIsStableWithinCurrentBoot() throws {
        let first = try XCTUnwrap(MeetingBootSession.currentIdentifier)
        let second = try XCTUnwrap(MeetingBootSession.currentIdentifier)

        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first, second)
    }

    func testAutomaticResumeRequiresSameKnownBootWithoutPowerFence() {
        XCTAssertTrue(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: "boot-a",
            currentBootSessionID: "boot-a",
            isPowerTransitionBlocked: false))
        XCTAssertFalse(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: "boot-a",
            currentBootSessionID: "boot-b",
            isPowerTransitionBlocked: false))
        XCTAssertFalse(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: nil,
            currentBootSessionID: "boot-a",
            isPowerTransitionBlocked: false))
        XCTAssertFalse(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: "boot-a",
            currentBootSessionID: nil,
            isPowerTransitionBlocked: false))
        XCTAssertFalse(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: "boot-a",
            currentBootSessionID: "boot-a",
            isPowerTransitionBlocked: true))
    }

    func testPowerFenceIsDurableAndSessionScoped() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let otherRoot = root.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: otherRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherRoot) }

        XCTAssertFalse(MeetingRecorderResumeFence.isBlocked(sessionRoot: root))
        XCTAssertFalse(MeetingRecorderResumeFence.isBlocked(sessionRoot: otherRoot))

        try MeetingRecorderResumeFence.block(
            sessionRoot: root,
            reason: .systemSleep,
            createdAt: Date(timeIntervalSince1970: 1_234),
            bootSessionID: "boot-a")

        XCTAssertTrue(MeetingRecorderResumeFence.isBlocked(sessionRoot: root))
        XCTAssertFalse(MeetingRecorderResumeFence.isBlocked(sessionRoot: otherRoot))
    }

    func testPowerFenceCreatesNotYetExistingPendingSessionRoot() throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let pendingRoot = parent.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingRoot.path))

        try MeetingRecorderResumeFence.block(
            sessionRoot: pendingRoot,
            reason: .systemSleep,
            createdAt: Date(timeIntervalSince1970: 1_234),
            bootSessionID: "boot-a")

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: pendingRoot.path,
            isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertTrue(MeetingRecorderResumeFence.isBlocked(sessionRoot: pendingRoot))
    }

    func testSessionConfigPersistsBootIdentifier() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = makeConfig(root: root, bootSessionID: "boot-a")

        try config.save(sessionRoot: root)
        let decoded = try MeetingRecorderSessionConfig.load(sessionRoot: root)

        XCTAssertEqual(decoded.bootSessionID, "boot-a")
    }

    func testLegacySessionConfigFailsClosedWithMissingBootIdentifier() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = makeConfig(root: root, bootSessionID: "boot-a")
        let encoded = try MeetingManifestStore.encoder.encode(config)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "bootSessionID")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try MeetingManifestStore.decoder.decode(
            MeetingRecorderSessionConfig.self,
            from: legacyData)

        XCTAssertNil(decoded.bootSessionID)
        XCTAssertFalse(MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: decoded.bootSessionID,
            currentBootSessionID: "boot-a",
            isPowerTransitionBlocked: false))
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-power-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeConfig(root: URL, bootSessionID: String?) -> MeetingRecorderSessionConfig {
        MeetingRecorderSessionConfig(
            sessionID: UUID(),
            meetingRecordingsDirectory: root,
            audioDirectory: root.appendingPathComponent("Audio", isDirectory: true),
            scopeKind: .processes,
            bundleIDs: ["com.example.meeting"],
            bootSessionID: bootSessionID)
    }
}
