//
//  TalkieCreateContract.swift
//  TalkieKit
//
//  Versioned, host-validated creation contract for first-class Talkie objects.
//

import CryptoKit
import Foundation

public enum TalkieCreateObjectType: String, Codable, Sendable {
    case note
}

public enum TalkieCreateSourceType: String, Codable, Sendable {
    case memo
}

public struct TalkieCreateSource: Codable, Equatable, Sendable {
    public let type: TalkieCreateSourceType
    public let id: UUID

    public init(type: TalkieCreateSourceType, id: UUID) {
        self.type = type
        self.id = id
    }
}

public struct TalkieCreateNoteData: Codable, Equatable, Sendable {
    public let markdown: String
    public let title: String?
    public let source: TalkieCreateSource?

    public init(markdown: String, title: String? = nil, source: TalkieCreateSource? = nil) {
        self.markdown = markdown
        self.title = title
        self.source = source
    }
}

public enum TalkieCreateOriginKind: String, Codable, Sendable {
    case cli
    case workflow
}

public struct TalkieCreateOrigin: Codable, Equatable, Sendable {
    public let kind: TalkieCreateOriginKind
    public let workflowId: UUID?
    public let runId: UUID?
    public let stepId: UUID?

    public init(
        kind: TalkieCreateOriginKind,
        workflowId: UUID? = nil,
        runId: UUID? = nil,
        stepId: UUID? = nil
    ) {
        self.kind = kind
        self.workflowId = workflowId
        self.runId = runId
        self.stepId = stepId
    }
}

public struct TalkieCreateRequest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumMarkdownBytes = 1_048_576
    public static let maximumTitleCharacters = 200
    public static let maximumIdempotencyKeyCharacters = 200

    public let schemaVersion: Int
    public let type: TalkieCreateObjectType
    public let data: TalkieCreateNoteData
    public let origin: TalkieCreateOrigin
    public let idempotencyKey: String

    public init(
        schemaVersion: Int = TalkieCreateRequest.currentSchemaVersion,
        type: TalkieCreateObjectType = .note,
        data: TalkieCreateNoteData,
        origin: TalkieCreateOrigin,
        idempotencyKey: String
    ) {
        self.schemaVersion = schemaVersion
        self.type = type
        self.data = data
        self.origin = origin
        self.idempotencyKey = idempotencyKey
    }

    /// Decode a wire request without silently accepting unknown or persistence-owned fields.
    public static func decodeAndValidate(_ input: Data) throws -> TalkieCreateRequest {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: input)
        } catch {
            throw TalkieCreateValidationError.invalidJSON
        }

        guard let root = json as? [String: Any] else {
            throw TalkieCreateValidationError.invalidJSON
        }
        try rejectUnknownKeys(
            in: root,
            allowed: ["schemaVersion", "type", "data", "origin", "idempotencyKey"],
            path: "$"
        )
        guard let data = root["data"] as? [String: Any] else {
            throw TalkieCreateValidationError.missingField("data")
        }
        try rejectUnknownKeys(in: data, allowed: ["markdown", "title", "source"], path: "data")
        if let source = data["source"] as? [String: Any] {
            try rejectUnknownKeys(in: source, allowed: ["type", "id"], path: "data.source")
        } else if data.keys.contains("source"), !(data["source"] is NSNull) {
            throw TalkieCreateValidationError.invalidField("data.source")
        }
        guard let origin = root["origin"] as? [String: Any] else {
            throw TalkieCreateValidationError.missingField("origin")
        }
        try rejectUnknownKeys(
            in: origin,
            allowed: ["kind", "workflowId", "runId", "stepId"],
            path: "origin"
        )

        let request: TalkieCreateRequest
        do {
            request = try JSONDecoder().decode(TalkieCreateRequest.self, from: input)
        } catch {
            throw TalkieCreateValidationError.invalidJSON
        }
        return try request.validated()
    }

    public func validated() throws -> TalkieCreateRequest {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw TalkieCreateValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard type == .note else {
            throw TalkieCreateValidationError.unsupportedType
        }

        let trimmedMarkdown = data.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMarkdown.isEmpty else {
            throw TalkieCreateValidationError.emptyMarkdown
        }
        guard data.markdown.utf8.count <= Self.maximumMarkdownBytes else {
            throw TalkieCreateValidationError.markdownTooLarge
        }

        let normalizedTitle = data.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedTitle, normalizedTitle.count > Self.maximumTitleCharacters {
            throw TalkieCreateValidationError.titleTooLong
        }

        let normalizedKey = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty, normalizedKey.count <= Self.maximumIdempotencyKeyCharacters else {
            throw TalkieCreateValidationError.invalidIdempotencyKey
        }

        switch origin.kind {
        case .cli:
            guard origin.workflowId == nil, origin.runId == nil, origin.stepId == nil else {
                throw TalkieCreateValidationError.invalidOrigin
            }
        case .workflow:
            guard origin.workflowId != nil, origin.runId != nil, origin.stepId != nil else {
                throw TalkieCreateValidationError.invalidOrigin
            }
            guard data.source != nil else {
                throw TalkieCreateValidationError.workflowRequiresSource
            }
        }

        return TalkieCreateRequest(
            schemaVersion: schemaVersion,
            type: type,
            data: TalkieCreateNoteData(
                markdown: data.markdown,
                title: normalizedTitle?.isEmpty == true ? nil : normalizedTitle,
                source: data.source
            ),
            origin: origin,
            idempotencyKey: normalizedKey
        )
    }

    public func requestFingerprint() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let digest = SHA256.hash(data: try encoder.encode(self))
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0\(hex)" : hex
        }.joined()
    }

    private static func rejectUnknownKeys(
        in object: [String: Any],
        allowed: Set<String>,
        path: String
    ) throws {
        if let unknown = object.keys.first(where: { !allowed.contains($0) }) {
            throw TalkieCreateValidationError.unknownField("\(path).\(unknown)")
        }
    }
}

public enum TalkieCreateValidationError: Error, Equatable, LocalizedError, Sendable {
    case invalidJSON
    case missingField(String)
    case invalidField(String)
    case unknownField(String)
    case unsupportedSchemaVersion(Int)
    case unsupportedType
    case emptyMarkdown
    case markdownTooLarge
    case titleTooLong
    case invalidIdempotencyKey
    case invalidOrigin
    case workflowRequiresSource

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "Invalid create request JSON."
        case .missingField(let field): return "Missing required field: \(field)."
        case .invalidField(let field): return "Invalid field: \(field)."
        case .unknownField(let field): return "Unknown or persistence-controlled field: \(field)."
        case .unsupportedSchemaVersion(let version): return "Unsupported create schema version: \(version)."
        case .unsupportedType: return "Only note creation is supported."
        case .emptyMarkdown: return "Note markdown must not be empty."
        case .markdownTooLarge: return "Note markdown exceeds the 1 MiB limit."
        case .titleTooLong: return "Note title exceeds 200 characters."
        case .invalidIdempotencyKey: return "Idempotency key must be between 1 and 200 characters."
        case .invalidOrigin: return "Create origin fields do not match the declared origin kind."
        case .workflowRequiresSource: return "Workflow-created notes require a source memo."
        }
    }
}

public struct TalkieCreateResult: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let id: UUID
    public let type: TalkieCreateObjectType
    public let title: String?
    public let createdAt: Date
    public let created: Bool

    public init(
        schemaVersion: Int,
        id: UUID,
        type: TalkieCreateObjectType,
        title: String?,
        createdAt: Date,
        created: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.type = type
        self.title = title
        self.createdAt = createdAt
        self.created = created
    }
}
