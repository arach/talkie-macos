// TLK-039 Lane D: merge per-feed word streams into display turns and payload.
// Contract rules live on MeetingMergeOutput; this type implements them.

import Foundation

private let log = Log(.transcription)

/// Joins per-feed annotated words into display speakers, bleed-marked words,
/// turn-formatted transcript text, and the meeting-audio workflow payload.
public struct MeetingMerger: Sendable {
    /// TLK-039 echo stance: mic-track words overlapping system-track words
    /// with high textual similarity within ±300 ms are marked bleed, never deleted.
    public static let bleedWindow: TimeInterval = 0.3

    /// Contract: localMic words map to this speaker id.
    public static let localSpeakerID = "local"

    /// Contract / TLK-039: single-local-speaker display label.
    public static let localSpeakerLabel = "You (mic)"

    /// Prefix for the ids assigned when the mic track is diarized
    /// (`local_0`, `local_1`, …).
    public static let localSpeakerIDPrefix = "local"

    /// First enriched merge. `MeetingMergeInput` has no revision field.
    public static let initialRevision = 1

    /// Implementation of TLK-039 "high textual similarity" for tokens of length ≥ 5.
    /// Short tokens require an exact normalized match so "yes"/"right" stay local.
    static let longTokenMinimumLength = 5
    static let longTokenMaxEditRatio: Double = 0.2

    /// TLK-039 `meeting.annotation.diarizeMic`. Off: every mic word is the one
    /// local speaker ("You (mic)"). On: a mic track that came back diarized with
    /// more than one speaker is split into "You (1)", "You (2)", … Bleed marking
    /// is unaffected either way — it runs on the raw mic words before any
    /// speaker mapping.
    public let diarizeMic: Bool

    public init(diarizeMic: Bool = false) {
        self.diarizeMic = diarizeMic
    }

    public func merge(_ input: MeetingMergeInput) -> MeetingMergeOutput {
        let remoteWords = input.wordsByFeed[.remoteMix] ?? []
        var localWords = input.wordsByFeed[.localMic] ?? []

        markBleed(localWords: &localWords, remoteWords: remoteWords)

        var words = remoteWords + localWords
        words.sort(by: Self.timelineOrder)

        let remoteMap = RemoteSpeakerMap(words: remoteWords)
        // Built from the full mic stream (bleed included) so the display-word
        // filter cannot renumber local speakers.
        let localMap = LocalSpeakerMap(words: localWords, enabled: diarizeMic)
        if localMap.isSplit {
            log.info("Mic track diarized into \(localMap.speakerCount) local speaker(s)")
        }
        let displayWords = words.filter { $0.bleed != true }
        let turns = buildTurns(from: displayWords, remoteMap: remoteMap, localMap: localMap)
        let speakers = speakersInAppearanceOrder(turns: turns)
        let transcriptText = Self.formatTranscript(turns)
        let bleedCount = words.filter { $0.bleed == true }.count
        if bleedCount > 0 {
            log.info("Marked \(bleedCount) bleed word(s); dropped from display turns only")
        }

        let payload = MeetingAudioPayload(
            status: input.status,
            revision: input.revision,
            audio: MeetingAudioPayload.AudioRef(objectId: input.sessionID, duration: input.duration),
            transcript: transcriptText,
            speakers: speakers,
            turns: turns,
            pauses: input.pauses,
            warnings: input.warnings
        )

        return MeetingMergeOutput(
            turns: turns,
            words: words,
            speakers: speakers,
            transcriptText: transcriptText,
            payload: payload
        )
    }

    // MARK: - Bleed

    /// Marks localMic words that echo remoteMix speech. Never deletes.
    private func markBleed(
        localWords: inout [MeetingAnnotatedWord],
        remoteWords: [MeetingAnnotatedWord]
    ) {
        guard !localWords.isEmpty, !remoteWords.isEmpty else { return }

        let remoteCandidates = remoteWords.filter { $0.kind == .word }
        guard !remoteCandidates.isEmpty else { return }

        for index in localWords.indices {
            guard localWords[index].kind == .word else { continue }
            let local = localWords[index]
            let isBleed = remoteCandidates.contains { remote in
                Self.isWithinBleedWindow(local, remote)
                    && Self.isTextuallySimilar(local.text, remote.text)
            }
            if isBleed {
                localWords[index].bleed = true
            }
        }
    }

    /// Start times within ±bleedWindow, or the word intervals overlap.
    static func isWithinBleedWindow(_ a: MeetingAnnotatedWord, _ b: MeetingAnnotatedWord) -> Bool {
        if abs(a.start - b.start) <= bleedWindow { return true }
        return a.start < b.end && b.start < a.end
    }

    /// Exact match after normalization; short tokens never fuzzy-match
    /// (TLK-039: "yes" vs "right" can be genuine local speech).
    static func isTextuallySimilar(_ a: String, _ b: String) -> Bool {
        let left = normalizeToken(a)
        let right = normalizeToken(b)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        let shortest = min(left.count, right.count)
        guard shortest >= longTokenMinimumLength else { return false }
        let distance = editDistance(left, right)
        let longest = max(left.count, right.count)
        return Double(distance) / Double(longest) <= longTokenMaxEditRatio
    }

    static func normalizeToken(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - Turns

    private func buildTurns(
        from words: [MeetingAnnotatedWord],
        remoteMap: RemoteSpeakerMap,
        localMap: LocalSpeakerMap
    ) -> [MeetingSpeakerTurn] {
        var turns: [MeetingSpeakerTurn] = []
        var currentID: String?
        var currentLabel: String?
        var currentStart: TimeInterval = 0
        var currentEnd: TimeInterval = 0
        var currentTexts: [String] = []

        func flush() {
            guard let id = currentID, let label = currentLabel else { return }
            let text = Self.joinWordTexts(currentTexts)
            guard !text.isEmpty else {
                currentID = nil
                currentLabel = nil
                currentTexts = []
                return
            }
            turns.append(
                MeetingSpeakerTurn(
                    speakerID: id,
                    speakerLabel: label,
                    start: currentStart,
                    end: currentEnd,
                    text: text
                )
            )
            currentID = nil
            currentLabel = nil
            currentTexts = []
        }

        for word in words {
            let identity = displayIdentity(for: word, remoteMap: remoteMap, localMap: localMap)
            if currentID != identity.id {
                flush()
                currentID = identity.id
                currentLabel = identity.label
                currentStart = word.start
                currentTexts = []
            }
            currentEnd = max(currentEnd, word.end)
            currentTexts.append(word.text)
        }
        flush()
        return turns
    }

    private func displayIdentity(
        for word: MeetingAnnotatedWord,
        remoteMap: RemoteSpeakerMap,
        localMap: LocalSpeakerMap
    ) -> (id: String, label: String) {
        switch word.feed {
        case .localMic:
            return localMap.identity(for: word.speaker)
        case .remoteMix:
            return remoteMap.identity(for: word.speaker)
        }
    }

    private func speakersInAppearanceOrder(turns: [MeetingSpeakerTurn]) -> [MeetingAudioPayload.Speaker] {
        var seen: Set<String> = []
        var speakers: [MeetingAudioPayload.Speaker] = []
        for turn in turns {
            guard seen.insert(turn.speakerID).inserted else { continue }
            speakers.append(MeetingAudioPayload.Speaker(id: turn.speakerID, label: turn.speakerLabel))
        }
        return speakers
    }

    public static func formatTranscript(_ turns: [MeetingSpeakerTurn]) -> String {
        turns.map { "\($0.speakerLabel): \($0.text)" }.joined(separator: "\n")
    }

    static func joinWordTexts(_ texts: [String]) -> String {
        var output = ""
        for raw in texts {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if output.isEmpty {
                output = text
                continue
            }
            if attachesToPrevious(text) {
                output += text
            } else {
                output += " " + text
            }
        }
        return output
    }

    private static func attachesToPrevious(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return ".,!?;:)'\"".contains(first)
    }

    private static func timelineOrder(_ a: MeetingAnnotatedWord, _ b: MeetingAnnotatedWord) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.feed != b.feed { return a.feed == .remoteMix }
        return a.end < b.end
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let left = Array(a)
        let right = Array(b)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}

/// First-appearance mapping of provider speaker ids → remote_N / Speaker N+1.
/// Remote mix is authoritative for remote speech (TLK-039).
private struct RemoteSpeakerMap {
    private var assigned: [String: (id: String, label: String)] = [:]

    init(words: [MeetingAnnotatedWord]) {
        for word in words {
            let key = word.speaker ?? "speaker_0"
            guard assigned[key] == nil else { continue }
            let index = assigned.count
            assigned[key] = (id: "remote_\(index)", label: "Speaker \(index + 1)")
        }
    }

    func identity(for providerSpeaker: String?) -> (id: String, label: String) {
        let key = providerSpeaker ?? "speaker_0"
        if let existing = assigned[key] {
            return existing
        }
        // Unseen id on a display word (should not happen if map was built
        // from the full remote stream): fall back to Speaker 1.
        return ("remote_0", "Speaker 1")
    }
}

/// Local-speaker mapping for the mic feed (TLK-039 `meeting.annotation.diarizeMic`).
///
/// Collapsed by default: every mic word is `local` / "You (mic)". Split only
/// when the flag is on AND the mic annotation actually came back with more than
/// one speaker — a diarized mic track that found one speaker is still one
/// person, and labelling them "You (1)" would be noise. Split ids are
/// `local_N` in first-appearance order with labels "You (N+1)".
private struct LocalSpeakerMap {
    private var assigned: [String: (id: String, label: String)] = [:]
    let isSplit: Bool

    init(words: [MeetingAnnotatedWord], enabled: Bool) {
        guard enabled else {
            self.isSplit = false
            return
        }

        var order: [String] = []
        var seen: Set<String> = []
        for word in words {
            guard let speaker = word.speaker, !speaker.isEmpty else { continue }
            guard seen.insert(speaker).inserted else { continue }
            order.append(speaker)
        }

        guard order.count > 1 else {
            self.isSplit = false
            return
        }

        for (index, speaker) in order.enumerated() {
            assigned[speaker] = (
                id: "\(MeetingMerger.localSpeakerIDPrefix)_\(index)",
                label: "You (\(index + 1))"
            )
        }
        self.isSplit = true
    }

    var speakerCount: Int { isSplit ? assigned.count : 1 }

    func identity(for providerSpeaker: String?) -> (id: String, label: String) {
        guard isSplit else {
            return (MeetingMerger.localSpeakerID, MeetingMerger.localSpeakerLabel)
        }
        if let speaker = providerSpeaker, let existing = assigned[speaker] {
            return existing
        }
        // Undiarized word inside an otherwise-diarized mic track: attribute it
        // to the first local speaker rather than inventing a new one.
        return ("\(MeetingMerger.localSpeakerIDPrefix)_0", "You (1)")
    }
}
