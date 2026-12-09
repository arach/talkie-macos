import Foundation
import XCTest
@testable import TalkieKit

final class TalkieMediaIndexTests: XCTestCase {
    func testLibraryPresentationPrecomputesGroupsAndLatestDayOrder() async throws {
        let calendar = Calendar.current
        let latestDay = calendar.startOfDay(for: Date())
        let early = TalkieObject(
            createdAt: try XCTUnwrap(calendar.date(byAdding: .hour, value: 1, to: latestDay))
        )
        let late = TalkieObject(
            createdAt: try XCTUnwrap(calendar.date(byAdding: .hour, value: 2, to: latestDay))
        )
        let older = TalkieObject(
            createdAt: try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: latestDay))
        )
        let index = TalkieMediaIndex()

        let presentation = await index.libraryPresentation(for: [late, older, early])

        XCTAssertEqual(presentation.latestDay, latestDay)
        XCTAssertEqual(presentation.latestDayItems.map(\.id), [early.id, late.id])
        XCTAssertEqual(presentation.groups.count, 2)
        XCTAssertEqual(presentation.groups.first?.items.map(\.id), [late.id, early.id])
        XCTAssertEqual(presentation.mediaSnapshots.count, 3)
    }

    func testObjectSnapshotReusesWorkAndInvalidatesWhenJSONChanges() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstFile = directory.appending(path: "first.png")
        let secondFile = directory.appending(path: "second.png")
        try writePlaceholder(to: firstFile)
        try writePlaceholder(to: secondFile)

        var object = TalkieObject(
            type: .capture,
            assetsJSON: try XCTUnwrap(assetsJSON(screenshotURL: firstFile)),
            metadataJSON: try XCTUnwrap(
                RecordingMetadata(app: AppContext(name: "First App")).toJSON()
            )
        )
        let index = TalkieMediaIndex()

        let firstSnapshots = await index.objectSnapshots(for: [object])
        assertImageURL(firstFile, in: firstSnapshots[object.id])
        let afterFirst = await index.diagnostics()

        let cachedSnapshots = await index.objectSnapshots(for: [object])
        assertImageURL(firstFile, in: cachedSnapshots[object.id])
        let afterCachedRead = await index.diagnostics()
        XCTAssertEqual(afterCachedRead, afterFirst)

        object.assetsJSON = try XCTUnwrap(assetsJSON(screenshotURL: secondFile))
        object.metadataJSON = try XCTUnwrap(
            RecordingMetadata(app: AppContext(name: "Second App")).toJSON()
        )

        let changedSnapshots = await index.objectSnapshots(for: [object])
        assertImageURL(secondFile, in: changedSnapshots[object.id])
        XCTAssertEqual(changedSnapshots[object.id]?.metadata?.app?.name, "Second App")

        let afterJSONChange = await index.diagnostics()
        XCTAssertEqual(afterJSONChange.assetDecodeCount, afterFirst.assetDecodeCount + 1)
        XCTAssertEqual(afterJSONChange.metadataDecodeCount, afterFirst.metadataDecodeCount + 1)
        XCTAssertEqual(afterJSONChange.mediaProbeCount, afterFirst.mediaProbeCount + 1)
    }

    func testFileSystemRefreshReprobesWithoutRedecodingJSON() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appending(path: "materializes-later.png")
        let object = TalkieObject(
            type: .capture,
            assetsJSON: try XCTUnwrap(assetsJSON(screenshotURL: file))
        )
        let index = TalkieMediaIndex()

        let missingSnapshots = await index.objectSnapshots(for: [object])
        XCTAssertNil(missingSnapshots[object.id]?.primaryMedia)
        let afterMissingRead = await index.diagnostics()

        try writePlaceholder(to: file)

        let cachedSnapshots = await index.objectSnapshots(for: [object])
        XCTAssertNil(cachedSnapshots[object.id]?.primaryMedia)
        let afterCachedRead = await index.diagnostics()
        XCTAssertEqual(afterCachedRead, afterMissingRead)

        let refreshedSnapshots = await index.objectSnapshots(
            for: [object],
            refreshFileSystem: true
        )
        assertImageURL(file, in: refreshedSnapshots[object.id])

        let afterFileRefresh = await index.diagnostics()
        XCTAssertEqual(afterFileRefresh.assetDecodeCount, afterMissingRead.assetDecodeCount)
        XCTAssertEqual(afterFileRefresh.metadataDecodeCount, afterMissingRead.metadataDecodeCount)
        XCTAssertEqual(afterFileRefresh.mediaProbeCount, afterMissingRead.mediaProbeCount + 1)
    }

    func testScreenshotDirectorySnapshotRequiresExplicitRefreshOrInvalidation() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstFile = directory.appending(path: "Talkie - Region - 1920x1080 - first.png")
        try writePlaceholder(to: firstFile)
        try writePlaceholder(to: directory.appending(path: "ignored.txt"))

        let index = TalkieMediaIndex()
        let firstSnapshot = await index.screenshotFiles(in: directory)
        XCTAssertEqual(
            firstSnapshot.map { $0.url.resolvingSymlinksInPath() },
            [firstFile.resolvingSymlinksInPath()]
        )
        XCTAssertEqual(firstSnapshot.first?.dimensions, "1920×1080")
        let afterFirstScan = await index.diagnostics()

        let secondFile = directory.appending(path: "Talkie - Window - 800x600 - second.png")
        try writePlaceholder(to: secondFile)

        let cachedSnapshot = await index.screenshotFiles(in: directory)
        XCTAssertEqual(
            cachedSnapshot.map { $0.url.resolvingSymlinksInPath() },
            [firstFile.resolvingSymlinksInPath()]
        )
        let afterCachedScan = await index.diagnostics()
        XCTAssertEqual(afterCachedScan, afterFirstScan)

        await index.invalidateScreenshotDirectory(directory)
        let invalidatedSnapshot = await index.screenshotFiles(in: directory)
        XCTAssertEqual(
            Set(invalidatedSnapshot.map { $0.url.resolvingSymlinksInPath() }),
            Set([firstFile.resolvingSymlinksInPath(), secondFile.resolvingSymlinksInPath()])
        )
        let afterInvalidatedScan = await index.diagnostics()
        XCTAssertEqual(
            afterInvalidatedScan.directoryScanCount,
            afterFirstScan.directoryScanCount + 1
        )
    }

    private func assetsJSON(screenshotURL: URL) -> String? {
        TalkieObjectAssets(
            screenshots: [
                RecordingScreenshot(
                    filename: screenshotURL.path,
                    timestampMs: 0,
                    captureMode: "region"
                ),
            ]
        ).toJSON()
    }

    private func assertImageURL(
        _ expectedURL: URL,
        in snapshot: TalkieObjectMediaSnapshot?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .image(let actualURL)? = snapshot?.primaryMedia else {
            XCTFail("Expected an image media snapshot", file: file, line: line)
            return
        }
        XCTAssertEqual(actualURL, expectedURL, file: file, line: line)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "TalkieMediaIndexTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func writePlaceholder(to url: URL) throws {
        try Data([0x00]).write(to: url)
    }
}
