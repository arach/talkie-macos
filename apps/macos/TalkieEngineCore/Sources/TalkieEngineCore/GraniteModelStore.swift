import CryptoKit
import Foundation
import TalkieKit

enum GraniteError: LocalizedError {
    case modelNotImported, runtimeMissing, invalidModel, emptyAudio, audioConversion
    case native(String)

    var errorDescription: String? {
        switch self {
        case .modelNotImported: return "Import the verified Granite Q8 model before using Granite dictation."
        case .runtimeMissing: return "The Granite runtime is not included in this Talkie build."
        case .invalidModel: return "This file does not match Talkie's verified Granite Q8 model."
        case .emptyAudio: return "This recording has no audio to transcribe."
        case .audioConversion: return "Talkie could not convert this recording for Granite."
        case .native(let message): return "Granite could not transcribe this recording: \(message)"
        }
    }
}

/// Only an explicit local import installs weights. Enumeration checks the file
/// size; every native load independently rechecks the full digest.
struct GraniteModelStore: Sendable {
    static let expectedSHA256 = "fc34cbe71f979a6aeb8bea08bfac88d5c62c1736c0bc845827e37c90f28e336c"
    static let expectedBytes: Int64 = 505_663_136
    let directory: URL
    let expectedHash: String
    let expectedSize: Int64
    var modelURL: URL { directory.appending(path: "granite-speech-5.0-470m-Q8_0.gguf") }

    init(directory: URL = TalkieEnvironment.current.componentAppSupportDirectory(named: "TalkieEngine")
        .appending(path: "Models/GraniteSpeech5", directoryHint: .isDirectory),
         expectedHash: String = Self.expectedSHA256, expectedSize: Int64 = Self.expectedBytes) {
        self.directory = directory
        self.expectedHash = expectedHash
        self.expectedSize = expectedSize
    }

    private struct Fingerprint: Equatable {
        let bytes: Int64
        let modificationDate: Date
        let fileNumber: UInt64
    }

    private func fingerprint(for url: URL) throws -> Fingerprint {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              let number = attributes[.systemFileNumber] as? NSNumber,
              attributes[.type] as? FileAttributeType == .typeRegular else { throw GraniteError.invalidModel }
        return Fingerprint(bytes: size.int64Value, modificationDate: modified, fileNumber: number.uint64Value)
    }

    var isInstalled: Bool {
        (try? fingerprint(for: modelURL).bytes) == expectedSize
    }

    func verifiedModelURL() throws -> URL {
        guard isInstalled else { throw GraniteError.modelNotImported }
        let before = try fingerprint(for: modelURL)
        guard try digest(modelURL) == expectedHash, try fingerprint(for: modelURL) == before else {
            throw GraniteError.invalidModel
        }
        return modelURL
    }

    func importModel(from source: URL) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: ".import-\(UUID().uuidString).gguf")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else { throw GraniteError.invalidModel }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            count += Int64(chunk.count)
            guard count <= expectedSize else { throw GraniteError.invalidModel }
            hasher.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == expectedSize, hash == expectedHash else { throw GraniteError.invalidModel }
        try output.synchronize()
        try output.close()
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: modelURL.path) {
            _ = try FileManager.default.replaceItemAt(modelURL, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: modelURL)
        }
    }

    private func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum GraniteRuntimeLocation {
    static func libraryURL() -> URL? {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["TALKIE_GRANITE_RUNTIME_LIBRARY"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        #endif
        guard let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let url = frameworks.appending(path: "GraniteRuntime/libtalkie-granite-transcribe.dylib")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
