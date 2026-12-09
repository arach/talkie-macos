import XCTest
@testable import TalkieKit

final class ParakeetModelInstallationTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParakeetModelInstallationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
        tempDirectory = nil
    }

    func testMarkerReportsInstalled() throws {
        XCTAssertFalse(
            ParakeetModelInstallation.isInstalled("v3", applicationSupportDirectory: tempDirectory)
        )

        try ParakeetModelInstallation.markDownloaded("v3", applicationSupportDirectory: tempDirectory)

        let status = ParakeetModelInstallation.status(
            for: "v3",
            applicationSupportDirectory: tempDirectory
        )

        XCTAssertTrue(status.markerExists)
        XCTAssertTrue(status.isInstalled)
        XCTAssertEqual(
            ParakeetModelInstallation.installedModelIds(applicationSupportDirectory: tempDirectory),
            ["v3"]
        )
    }

    func testDefaultTalkieMarkerRootUsesCurrentEnvironment() {
        XCTAssertEqual(
            ParakeetModelInstallation.talkieModelsBaseURL(),
            TalkieEnvironment.current.appSupportDirectory
                .appendingPathComponent("ParakeetModels", isDirectory: true)
        )
    }

    func testFluidAudioPayloadReportsInstalledWithoutMarker() throws {
        let modelDirectory = ParakeetModelInstallation.fluidAudioModelsBaseURL(
            applicationSupportDirectory: tempDirectory
        )
        .appendingPathComponent("parakeet-tdt-0.6b-v3-coreml", isDirectory: true)

        try writeArtifacts(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "v3"),
            to: modelDirectory
        )

        let status = ParakeetModelInstallation.status(
            for: "v3",
            applicationSupportDirectory: tempDirectory
        )

        XCTAssertFalse(status.markerExists)
        XCTAssertEqual(status.installedFluidAudioDirectoryURL, modelDirectory)
        XCTAssertTrue(status.isInstalled)
    }

    func testLegacyFluidAudioPayloadReportsInstalledWithoutMarker() throws {
        let modelDirectory = ParakeetModelInstallation.fluidAudioModelsBaseURL(
            applicationSupportDirectory: tempDirectory
        )
        .appendingPathComponent("parakeet-tdt-0.6b-v3", isDirectory: true)

        try writeArtifacts(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "v3"),
            to: modelDirectory
        )

        let status = ParakeetModelInstallation.status(
            for: "v3",
            applicationSupportDirectory: tempDirectory
        )

        XCTAssertFalse(status.markerExists)
        XCTAssertEqual(status.installedFluidAudioDirectoryURL, modelDirectory)
        XCTAssertTrue(status.isInstalled)
    }

    /// The other payload tests write exactly the files `requiredFluidAudioArtifacts`
    /// asks for, so they pass no matter what that list says. Pin the literal names
    /// FluidAudio actually writes (`ModelNames.ASR`) so drift is caught here.
    func testRequiredArtifactsMatchFluidAudioModelNames() {
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "v2"),
            [
                "Preprocessor.mlmodelc",
                "Encoder.mlmodelc",
                "Decoder.mlmodelc",
                "JointDecision.mlmodelc",
                "parakeet_vocab.json"
            ]
        )
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "v3"),
            [
                "Preprocessor.mlmodelc",
                "Encoder.mlmodelc",
                "Decoder.mlmodelc",
                "JointDecisionv3.mlmodelc",
                "parakeet_vocab.json"
            ]
        )
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "110m"),
            [
                "Preprocessor.mlmodelc",
                "Decoder.mlmodelc",
                "JointDecision.mlmodelc",
                "parakeet_vocab.json"
            ]
        )
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "ja"),
            [
                "Preprocessor.mlmodelc",
                "Encoder.mlmodelc",
                "Decoderv2.mlmodelc",
                "Jointerv2.mlmodelc",
                "vocab.json"
            ]
        )
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "zh"),
            [
                "Preprocessor.mlmodelc",
                "Decoder.mlmodelc",
                "vocab.json"
            ]
        )
        XCTAssertEqual(
            ParakeetModelInstallation.requiredFluidAudioArtifacts(for: "ja-ctc"),
            [
                "Preprocessor.mlmodelc",
                "Encoder.mlmodelc",
                "CtcDecoder.mlmodelc",
                "vocab.json"
            ]
        )
    }

    /// v3 ships an extra `parakeet_v3_vocab.json` alongside the shared vocabulary;
    /// its presence must not affect detection, and its absence must not be required.
    func testRealWorldV3PayloadReportsInstalled() throws {
        let modelDirectory = ParakeetModelInstallation.fluidAudioModelsBaseURL(
            applicationSupportDirectory: tempDirectory
        )
        .appendingPathComponent("parakeet-tdt-0.6b-v3-coreml", isDirectory: true)

        try writeArtifacts(
            [
                "config.json",
                "Decoder.mlmodelc",
                "Encoder.mlmodelc",
                "JointDecisionv3.mlmodelc",
                "parakeet_v3_vocab.json",
                "parakeet_vocab.json",
                "Preprocessor.mlmodelc"
            ],
            to: modelDirectory
        )

        XCTAssertTrue(
            ParakeetModelInstallation.isInstalled("v3", applicationSupportDirectory: tempDirectory)
        )
    }

    func testIncompleteFluidAudioPayloadIsNotInstalled() throws {
        let modelDirectory = ParakeetModelInstallation.fluidAudioModelsBaseURL(
            applicationSupportDirectory: tempDirectory
        )
        .appendingPathComponent("parakeet-tdt-0.6b-v3-coreml", isDirectory: true)

        try writeArtifacts(["Encoder.mlmodelc", "parakeet_vocab.json"], to: modelDirectory)

        let status = ParakeetModelInstallation.status(
            for: "v3",
            applicationSupportDirectory: tempDirectory
        )

        XCTAssertNil(status.installedFluidAudioDirectoryURL)
        XCTAssertFalse(status.isInstalled)
    }

    private func writeArtifacts(_ artifactNames: [String], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for artifactName in artifactNames {
            let artifactURL = directory.appendingPathComponent(artifactName)
            if artifactName.hasSuffix(".mlmodelc") {
                try FileManager.default.createDirectory(at: artifactURL, withIntermediateDirectories: true)
            } else {
                try Data("{}".utf8).write(to: artifactURL)
            }
        }
    }
}
