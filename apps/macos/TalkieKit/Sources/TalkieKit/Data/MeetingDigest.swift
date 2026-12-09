//
//  MeetingDigest.swift
//  TalkieKit
//
//  The Swift-side READER for the meeting digest — deliberately not the schema.
//
//  The digest document (`talkie.meeting.digest/3`) is owned by TalkieServer's
//  src/talkie/meeting-digest.ts, the single implementation of meeting-structure
//  derivation. Swift stores the document as an opaque JSON string on
//  `TalkieObjectAssets.meetingDigestJSON` and hands it to consumers (the tape
//  viewer, the transcripts-folder writer) verbatim. Modeling the full schema
//  here would create a second copy of it to rot; this envelope decodes only
//  what native code needs to decide whether the cached digest is current.
//

import Foundation

/// Partial decode of a meeting digest: enough to gate on and no more.
public struct MeetingDigestEnvelope: Decodable, Sendable {

    /// The schema this build knows how to consume. A cached digest with any
    /// other value is recomputed rather than served — that is how a schema
    /// bump invalidates every pre-cooked digest without a migration.
    public static let expectedSchema = "talkie.meeting.digest/3"

    /// The segmentation this build expects a cached digest to have been built
    /// by.
    ///
    /// Schema and revision between them miss a case: the document shape and
    /// the meeting's audio can both be unchanged while the ALGORITHM that
    /// derived the structure has moved on. That happened when passages gained
    /// a target length — every stored digest still validated, so every long
    /// meeting kept serving the single passage the old rule produced, and no
    /// amount of re-sweeping would have replaced it. Comparing the generator
    /// closes that hole without spending a schema bump on a change that does
    /// not break the shape.
    public static let expectedAlgo = "largest-gap-jump+target-subdivide"

    public struct Generator: Decodable, Sendable {
        public var audioRevision: Int?
        /// Absent in digests written before the generator was recorded, which
        /// are by definition not the current algorithm.
        public var algo: String?
    }

    public struct PassageStub: Decodable, Sendable {
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public var schema: String
    public var generator: Generator
    public var passages: [PassageStub]

    public static func from(json: String?) -> MeetingDigestEnvelope? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MeetingDigestEnvelope.self, from: data)
    }

    /// Whether the digest `assets` carries still describes `assets`.
    ///
    /// False when there is no digest, when its schema is not the one this
    /// build consumes, when it was derived by an older segmentation, or when
    /// the annotation state has moved past the revision the digest was
    /// computed from (`MeetingAudioRevision` is the same authority the notes
    /// re-emit rule compares against).
    public static func isCurrent(in assets: TalkieObjectAssets?) -> Bool {
        guard let envelope = from(json: assets?.meetingDigestJSON) else { return false }
        guard envelope.schema == expectedSchema else { return false }
        guard envelope.generator.algo == expectedAlgo else { return false }
        return envelope.generator.audioRevision == MeetingAudioRevision.current(for: assets)
    }
}

/// The parts of a digest a native summary view needs.
///
/// Separate from `MeetingDigestEnvelope`, which stays minimal because it runs
/// on every list row to gate currency. This one is decoded only when something
/// actually draws a meeting's shape — the Home beam — and still models a
/// subset rather than the whole schema, for the reason the file header gives:
/// a full Swift mirror of the document would be a second copy to rot.
///
/// The tape viewer does not use this. It receives the raw JSON and reads the
/// complete document in one place, which is the point of the design.
public struct MeetingDigestSummary: Decodable, Sendable {

    public struct Voice: Decodable, Sendable, Identifiable {
        public var id: String
        public var label: String?
        public var share: Double
        public var speakingTime: TimeInterval

        /// What to call this voice in a list. Labels are renameable and often
        /// still read "Speaker 1", so an absent label falls back to the id
        /// rather than inventing a name.
        public var displayName: String { label ?? id }

        public var isLocal: Bool { id == "local" }
    }

    public struct Energy: Decodable, Sendable {
        /// Engagement per bucket on a FIXED scale shared by every meeting —
        /// not normalized to this meeting's own peak. A list can compare two
        /// meetings only because of that.
        public var values: [Double]

        /// The largest value in `values`.
        ///
        /// For the surface that wants THIS meeting's full dynamic range — the
        /// detail tape, where you are looking at one meeting and a flat trace
        /// wastes the track. Read from the document rather than recomputed,
        /// so a viewer that resampled first cannot arrive at a different
        /// answer than the one the digest recorded.
        public var peak: Double?

        /// Which generation of the terms produced these values.
        public var algo: String?
    }

    public struct Passage: Decodable, Sendable, Identifiable {
        public var index: Int
        public var start: TimeInterval
        public var end: TimeInterval
        public var voices: [String]
        public var excerpt: String?
        /// Mean engagement across this passage, same fixed scale as the series.
        public var energy: Double?
        /// Present only when a notes run has titled this passage.
        public var title: String?

        public var id: Int { index }
    }

    public var schema: String
    public var duration: TimeInterval
    public var voices: [Voice]
    public var energy: Energy
    public var passages: [Passage]

    public static func from(json: String?) -> MeetingDigestSummary? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MeetingDigestSummary.self, from: data)
    }

    /// Everyone except you, in the order the digest ranked them.
    public var remoteVoices: [Voice] { voices.filter { !$0.isLocal } }

    /// How many people were in the room, you included.
    public var participantCount: Int { voices.count }

    /// The passage containing `time`, for hover readouts.
    public func passage(at time: TimeInterval) -> Passage? {
        passages.first { time >= $0.start && time < $0.end } ?? passages.last
    }

    /// The liveliest stretch of the meeting.
    ///
    /// For surfaces that have to quote a meeting nothing has summarized. The
    /// obvious pick — the opening line — is reliably the worst one available:
    /// meetings open with "alright, I think that's everyone", which is the
    /// least informative sentence anybody says. The stretch where the floor
    /// changed hands fastest is where the decisions and the recaps are.
    ///
    /// Ranked on the `energy` the digest already recorded per passage, so this
    /// is a lookup rather than a second opinion about the same question.
    public var busiestPassage: Passage? {
        passages.max { ($0.energy ?? 0) < ($1.energy ?? 0) }
    }
}
