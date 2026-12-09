//
//  TalkieObjectReader.swift
//  TalkieKit
//
//  Shared read-only queries for Talkie objects.
//

import Foundation
import GRDB

public enum TalkieObjectReaderError: LocalizedError, Equatable, Sendable {
    case memoIDPrefixTooShort(minimumLength: Int)
    case ambiguousMemoIDPrefix(String)

    public var errorDescription: String? {
        switch self {
        case .memoIDPrefixTooShort(let minimumLength):
            return "Memo ID prefixes must contain at least \(minimumLength) hexadecimal characters."
        case .ambiguousMemoIDPrefix(let prefix):
            return "Memo ID prefix `\(prefix)` matches more than one memo."
        }
    }
}

public struct TalkieObjectReader: Sendable {
    public static let minimumMemoIDPrefixLength = 8

    private let reader: any DatabaseReader

    public init(reader: any DatabaseReader) {
        self.reader = reader
    }

    public func fetchMemos(
        limit: Int = 50,
        offset: Int = 0,
        since: Date? = nil
    ) throws -> [TalkieObject] {
        guard limit > 0 else { return [] }

        return try reader.read { database in
            var request = TalkieObject
                .filter(TalkieObject.Columns.type == TalkieObjectType.memo.rawValue)
                .filter(TalkieObject.Columns.deletedAt == nil)

            if let since {
                request = request.filter(TalkieObject.Columns.createdAt >= since)
            }

            return try request
                .order(
                    TalkieObject.Columns.createdAt.desc,
                    TalkieObject.Columns.id.asc
                )
                .limit(limit, offset: max(offset, 0))
                .fetchAll(database)
        }
    }

    public func fetchMemo(idPrefix: String) throws -> TalkieObject? {
        let normalizedPrefix = idPrefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing("-", with: "")
            .uppercased()

        guard !normalizedPrefix.isEmpty,
              normalizedPrefix.allSatisfy(\.isHexDigit) else {
            return nil
        }

        guard normalizedPrefix.count >= Self.minimumMemoIDPrefixLength else {
            throw TalkieObjectReaderError.memoIDPrefixTooShort(
                minimumLength: Self.minimumMemoIDPrefixLength
            )
        }

        return try reader.read { database in
            let matches = try TalkieObject.fetchAll(
                database,
                sql: """
                    SELECT *
                    FROM recordings
                    WHERE type = ?
                      AND deletedAt IS NULL
                      AND (
                        (typeof(id) = 'text' AND upper(replace(id, '-', '')) LIKE ? || '%')
                        OR (typeof(id) = 'blob' AND upper(hex(id)) LIKE ? || '%')
                    )
                    ORDER BY createdAt DESC, id ASC
                    LIMIT 2
                    """,
                arguments: [
                    TalkieObjectType.memo.rawValue,
                    normalizedPrefix,
                    normalizedPrefix,
                ]
            )

            guard matches.count < 2 else {
                throw TalkieObjectReaderError.ambiguousMemoIDPrefix(normalizedPrefix)
            }
            return matches.first
        }
    }
}
