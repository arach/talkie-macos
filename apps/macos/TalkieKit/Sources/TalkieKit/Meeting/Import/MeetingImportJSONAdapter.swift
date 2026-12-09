import Foundation

/// The stable interchange adapter. Users or external tools can convert an
/// export into this JSON contract without Talkie carrying a vendor parser.
public struct MeetingImportJSONAdapter: MeetingImportAdapter {
    public let identifier = "talkie.normalized-meeting-json.v1"

    public init() {}

    public func normalize(_ input: Data) throws -> MeetingImportPackage {
        let package = try Self.decoder().decode(MeetingImportPackage.self, from: input)
        return try package.validated()
    }

    public func encode(_ package: MeetingImportPackage) throws -> Data {
        try package.validate()
        return try Self.encoder().encode(package)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)

            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) {
                return date
            }

            let wholeSeconds = ISO8601DateFormatter()
            wholeSeconds.formatOptions = [.withInternetDateTime]
            if let date = wholeSeconds.date(from: value) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected an ISO 8601 timestamp."
            )
        }
        return decoder
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }
}
