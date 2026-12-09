import Foundation

/// Provider-neutral HTTP failure metadata used by retry owners.
public struct HTTPResponseFailure: Error, LocalizedError, Sendable, Equatable {
    public var statusCode: Int
    public var responseBody: String?
    public var retryAfter: TimeInterval?

    public init(
        statusCode: Int,
        responseBody: String?,
        retryAfter: TimeInterval?
    ) {
        self.statusCode = statusCode
        self.responseBody = responseBody
        self.retryAfter = retryAfter
    }

    public var errorDescription: String? {
        let detail = responseBody.map { ": \($0)" } ?? ""
        return "HTTP \(statusCode)\(detail)"
    }
}
