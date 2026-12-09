import Foundation

/// Strictly validates the externally supplied scope for a meeting recording.
///
/// An empty object is retained as the explicit manual-recording contract used
/// by Talkie. Every non-empty request must state an unambiguous valid scope.
struct MeetingStartRequestParser {
    enum Selection: Equatable, Sendable {
        case defaultMeetingApps
        case global
        case processes(bundleIDs: [String])

        var logName: String {
            switch self {
            case .defaultMeetingApps: "default-meeting-apps"
            case .global: "global"
            case .processes: "processes"
            }
        }
    }

    enum ValidationError: Error, Equatable, Sendable {
        case missingBody
        case malformedJSON
        case unknownFields([String])
        case missingScope
        case unsupportedScope
        case missingProcessBundleIDs
        case invalidProcessBundleID
        case unexpectedBundleIDs
    }

    private struct Payload: Decodable {
        let scope: String?
        let bundleIDs: [String]?
    }

    static func parse(_ body: Data?) throws -> Selection {
        guard let body, !body.isEmpty else {
            throw ValidationError.missingBody
        }

        let object: [String: Any]
        do {
            guard let decodedObject = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw ValidationError.malformedJSON
            }
            object = decodedObject
        } catch let error as ValidationError {
            throw error
        } catch {
            throw ValidationError.malformedJSON
        }

        let allowedFields = Set(["scope", "bundleIDs"])
        let unknownFields = Set(object.keys).subtracting(allowedFields).sorted()
        guard unknownFields.isEmpty else {
            throw ValidationError.unknownFields(unknownFields)
        }

        guard !object.isEmpty else {
            return .defaultMeetingApps
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: body)
        } catch {
            throw ValidationError.malformedJSON
        }

        guard let scope = payload.scope else {
            throw ValidationError.missingScope
        }

        switch scope {
        case "global":
            guard !object.keys.contains("bundleIDs") else {
                throw ValidationError.unexpectedBundleIDs
            }
            return .global

        case "processes":
            guard let bundleIDs = payload.bundleIDs, !bundleIDs.isEmpty else {
                throw ValidationError.missingProcessBundleIDs
            }
            guard bundleIDs.allSatisfy({ bundleID in
                !bundleID.isEmpty
                    && bundleID == bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            }) else {
                throw ValidationError.invalidProcessBundleID
            }
            return .processes(bundleIDs: bundleIDs)

        default:
            throw ValidationError.unsupportedScope
        }
    }
}

extension MeetingStartRequestParser.ValidationError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingBody:
            "Meeting start requires a JSON body"
        case .malformedJSON:
            "Meeting start body must be a valid JSON object with supported field types"
        case .unknownFields(let fields):
            "Unknown meeting start fields: \(fields.joined(separator: ", "))"
        case .missingScope:
            "scope is required unless the meeting start body is an empty object"
        case .unsupportedScope:
            "scope must be global or processes"
        case .missingProcessBundleIDs:
            "processes scope requires at least one bundle ID"
        case .invalidProcessBundleID:
            "bundleIDs must contain non-empty, trimmed bundle identifiers"
        case .unexpectedBundleIDs:
            "bundleIDs is not allowed for global scope"
        }
    }
}
