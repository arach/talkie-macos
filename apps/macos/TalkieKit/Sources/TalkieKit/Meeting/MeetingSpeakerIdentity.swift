//
//  MeetingSpeakerIdentity.swift
//  TalkieKit
//
//  Durable, user-owned speaker labels for TLK-039 meetings.
//

import Foundation

/// One explicit correction to a diarized speaker label.
///
/// New rows encode a structured value. The custom decoder also accepts the
/// provisional string values written by early TLK-039 builds so existing
/// meetings stay readable while the correction model becomes durable.
public struct MeetingSpeakerCorrection: Codable, Sendable, Equatable, Identifiable,
    ExpressibleByStringLiteral {

    public enum Source: String, Codable, Sendable {
        case manual
        case transcript
        case calendar
        case accessibility
    }

    public var id: String
    public var speakerID: String
    public var previousLabel: String
    public var label: String
    public var source: Source
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        speakerID: String,
        previousLabel: String,
        label: String,
        source: Source = .manual,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.speakerID = speakerID
        self.previousLabel = previousLabel
        self.label = label
        self.source = source
        self.createdAt = createdAt
    }

    /// Source compatibility for tests and early call sites that still spell
    /// provisional correction ops as string literals.
    public init(stringLiteral value: String) {
        self = Self.legacy(value)
    }

    public init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            self = Self.legacy(value)
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        speakerID = try container.decode(String.self, forKey: .speakerID)
        previousLabel = try container.decode(String.self, forKey: .previousLabel)
        label = try container.decode(String.self, forKey: .label)
        source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .manual
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
    }

    private static func legacy(_ value: String) -> Self {
        let normalized = value.replacing("=", with: " -> ")
        let parts = normalized.components(separatedBy: " -> ")
        let head = parts.first ?? ""
        let speakerID = head
            .replacing("rename:", with: "")
            .replacing("rename ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = parts.count > 1
            ? parts.dropFirst().joined(separator: " -> ").trimmingCharacters(in: .whitespacesAndNewlines)
            : value

        return Self(
            id: "legacy:\(value)",
            speakerID: speakerID,
            previousLabel: "",
            label: label,
            source: .manual,
            createdAt: .distantPast
        )
    }
}

/// Applies a batch of confirmed label changes as one annotation revision.
public enum MeetingSpeakerIdentity {

    /// Updates every turn for each speaker, appends auditable corrections,
    /// invalidates the derived tape digest, and bumps the revision exactly
    /// once. Empty and unchanged labels are ignored.
    @discardableResult
    public static func applyRenames(
        _ labelsBySpeakerID: [String: String],
        sourcesBySpeakerID: [String: MeetingSpeakerCorrection.Source] = [:],
        to assets: inout TalkieObjectAssets,
        at date: Date = Date()
    ) -> Bool {
        guard var turns = assets.speakerTurns, !turns.isEmpty else { return false }

        var currentLabels: [String: String] = [:]
        for turn in turns where currentLabels[turn.speakerID] == nil {
            currentLabels[turn.speakerID] = turn.speakerLabel
        }

        var changes: [String: String] = [:]
        for (speakerID, proposedLabel) in labelsBySpeakerID {
            let label = proposedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty,
                  let previous = currentLabels[speakerID],
                  label != previous else { continue }
            changes[speakerID] = label
        }
        guard !changes.isEmpty else { return false }

        for index in turns.indices {
            if let label = changes[turns[index].speakerID] {
                turns[index].speakerLabel = label
            }
        }

        var corrections = assets.speakerCorrections ?? []
        for speakerID in currentLabels.keys.sorted() {
            guard let label = changes[speakerID], let previous = currentLabels[speakerID] else { continue }
            corrections.append(MeetingSpeakerCorrection(
                speakerID: speakerID,
                previousLabel: previous,
                label: label,
                source: sourcesBySpeakerID[speakerID] ?? .manual,
                createdAt: date
            ))
        }

        assets.speakerTurns = turns
        assets.speakerCorrections = corrections
        assets.meetingDigestJSON = nil
        MeetingAudioRevision.bump(&assets)
        return true
    }
}
