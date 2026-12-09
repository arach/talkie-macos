//
//  MeetingNotesComposer.swift
//  TalkieKit
//
//  TLK-039 M5. The pure half of meeting-notes generation: the prompt, the
//  tolerant parse of the model's JSON reply, and the deterministic markdown
//  render. Kept out of the app target so it is unit-testable and so the app
//  service is only I/O (LLM call, repository write).
//
//  Prompt lineage: archive PR #137's "Meeting Notes" workflow. Its two LLM
//  steps (extract → format) collapse to one here: the model returns structured
//  JSON, and Talkie renders the markdown itself, so the rendered document can
//  never disagree with the structured fields stored on the run.
//

import Foundation

/// What the model is asked to return, before it becomes a `MeetingNotesRun`.
public struct MeetingNotesDraft: Codable, Sendable, Equatable {
    public var summary: String
    public var decisions: [String]
    public var actionItems: [MeetingActionItem]
    public var openQuestions: [String]
    public var followUps: [String]
    /// Subjects, in time order. Structural rather than prose: these decorate
    /// the tape's passages and are the only part of a draft with timestamps.
    public var themes: [MeetingNotesTheme]

    public init(
        summary: String = "",
        decisions: [String] = [],
        actionItems: [MeetingActionItem] = [],
        openQuestions: [String] = [],
        followUps: [String] = [],
        themes: [MeetingNotesTheme] = []
    ) {
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.followUps = followUps
        self.themes = themes
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        summary = try values.decode(String.self, forKey: .summary)
        decisions = try values.decode([String].self, forKey: .decisions)
        actionItems = try values.decode([MeetingActionItem].self, forKey: .actionItems)
        openQuestions = try values.decode([String].self, forKey: .openQuestions)
        followUps = try values.decode([String].self, forKey: .followUps)
        themes = try values.decodeIfPresent([MeetingNotesTheme].self, forKey: .themes) ?? []
    }

    public var isEmpty: Bool {
        summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && decisions.isEmpty
            && actionItems.isEmpty
            && openQuestions.isEmpty
            && followUps.isEmpty
            && themes.isEmpty
    }
}

public enum MeetingNotesComposerError: Error, Equatable {
    /// The reply contained no JSON object at all.
    case noJSONObject
    /// A JSON object was found but decoded to nothing usable.
    case emptyDraft
}

public enum MeetingNotesComposer {

    // MARK: - Prompt

    /// Stable system prompt. Two non-negotiables carried over from the
    /// archived workflow: never invent people, and speaker labels are only
    /// usable when the payload actually contains speaker evidence.
    public static let systemPrompt = """
    You turn recorded meetings into accurate, practical notes. Be concise, \
    preserve uncertainty, and never invent participants, owners, or deadlines. \
    You reply with a single JSON object and nothing else.
    """

    /// User prompt for one meeting. `payloadJSON` is the
    /// `talkie.vox.transform.meeting-audio.v1` document.
    public static func userPrompt(
        payloadJSON: String,
        title: String?,
        status: MeetingAudioPayload.Status,
        speakerLabels: [String],
        warnings: [String]
    ) -> String {
        var lines: [String] = []
        lines.append("Write meeting notes from Talkie's meeting-audio payload.")
        lines.append("")
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Meeting title: \(title)")
        }
        lines.append("Payload status: \(status.rawValue)")
        switch status {
        case .diarized:
            lines.append(
                "Speaker labels present in the payload: \(speakerLabels.joined(separator: ", ")). "
                + "These labels are the ONLY names you may use. \"You (mic)\" is the person "
                + "recording; use their real name only if someone says it in the transcript."
            )
        case .transcriptOnly:
            lines.append(
                "This payload has no speaker separation. Do not attribute anything to a "
                + "speaker and leave every action item owner null."
            )
        }
        if !warnings.isEmpty {
            lines.append(
                "Capture warnings (the recording is incomplete in these ways — say so in the "
                + "summary if it affects what was captured): \(warnings.joined(separator: "; "))"
            )
        }
        lines.append("")
        lines.append("Payload:")
        lines.append(payloadJSON)
        lines.append("")
        lines.append("Return ONLY a JSON object with this exact shape:")
        lines.append("""
        {
          "summary": "3-5 sentences on what this meeting was about and where it landed",
          "decisions": ["a decision the group actually settled"],
          "actionItems": [{"text": "a specific thing someone will do", "owner": "speaker label or null"}],
          "openQuestions": ["a question raised and left unanswered"],
          "followUps": ["something to send, schedule, or confirm afterwards"],
          "themes": [{"title": "3-6 words naming one subject", "summary": "one sentence, or null", "startSeconds": 0, "endSeconds": 600}]
        }
        """)
        lines.append("")
        lines.append("Rules:")
        lines.append("- Every field is required; use an empty array when there is nothing to report.")
        lines.append("- Never invent owners, attendees, deadlines, or decisions. Omit rather than guess.")
        lines.append("- An owner must be one of the payload's speaker labels, or null.")
        lines.append("- A decision is something settled, not something merely discussed.")
        lines.append("- `pauses` in the payload are deliberate recording pauses; content is missing there. Do not narrate across a pause as if it were continuous.")
        lines.append("- Quote sparingly and only from the transcript.")
        lines.append(
            "- `themes` splits the meeting into the subjects it actually moved through, in time "
            + "order, covering it end to end with no overlaps and no gaps. Use the payload's turn "
            + "timestamps for the bounds."
        )
        lines.append(
            "- Prefer a handful of substantial themes over many small ones: a theme is something "
            + "you would put in a table of contents, not every change of sentence."
        )
        lines.append("- A theme title names the subject. It is not a summary and takes no trailing punctuation.")
        return lines.joined(separator: "\n")
    }

    /// Full prompt pair for one row's payload.
    public static func prompt(
        payload: MeetingAudioPayload,
        title: String?
    ) -> (system: String, user: String) {
        let json = MeetingAudioPayloadBuilder.json(payload) ?? payload.transcript
        return (
            system: systemPrompt,
            user: userPrompt(
                payloadJSON: json,
                title: title,
                status: payload.status,
                speakerLabels: payload.speakers.map(\.label),
                warnings: payload.warnings
            )
        )
    }

    // MARK: - Parse

    /// Tolerant parse of a model reply against the payload it was generated
    /// from. The payload is what makes owner attribution checkable: its speaker
    /// labels are the allowlist, and its status decides whether attribution is
    /// permitted at all.
    public static func parseDraft(
        _ reply: String,
        payload: MeetingAudioPayload
    ) throws -> MeetingNotesDraft {
        try parseDraft(
            reply,
            allowedOwnerLabels: payload.speakers.map(\.label),
            status: payload.status
        )
    }

    /// Tolerant parse of a model reply: strips prose and code fences, then
    /// decodes the first balanced JSON object. Accepts the shapes models
    /// actually emit — action items as strings, as `{task, owner}`, or as
    /// `{text, owner}`; owner as null, "", or "unknown".
    ///
    /// Owner enforcement (review S4) — the model is never trusted with names:
    /// - `.transcriptOnly` forces every owner to nil, whatever the model said;
    /// - with an allowlist, an owner survives only when it is exactly one of the
    ///   payload's speaker labels, so a hallucinated "Alice" is dropped;
    /// - `allowedOwnerLabels: nil` means "no payload context available" and
    ///   applies placeholder filtering only. Callers that have a payload should
    ///   use `parseDraft(_:payload:)`.
    public static func parseDraft(
        _ reply: String,
        allowedOwnerLabels: [String]? = nil,
        status: MeetingAudioPayload.Status = .diarized
    ) throws -> MeetingNotesDraft {
        guard let objectText = firstJSONObject(in: reply),
              let data = objectText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw MeetingNotesComposerError.noJSONObject
        }

        let draft = MeetingNotesDraft(
            summary: string(root["summary"]) ?? "",
            decisions: stringList(root["decisions"]),
            actionItems: actionItems(root["actionItems"] ?? root["action_items"],
                                     allowedOwnerLabels: allowedOwnerLabels,
                                     status: status),
            openQuestions: stringList(root["openQuestions"] ?? root["questions"]),
            followUps: stringList(root["followUps"] ?? root["follow_ups"]),
            themes: themes(root["themes"] ?? root["chapters"])
        )
        guard !draft.isEmpty else { throw MeetingNotesComposerError.emptyDraft }
        return draft
    }

    /// First balanced `{ … }` run in the text, ignoring braces inside strings.
    static func firstJSONObject(in text: String) -> String? {
        let characters = Array(text)
        var start: Int?
        var depth = 0
        var inString = false
        var escaped = false

        for (index, character) in characters.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            switch character {
            case "\"":
                inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}":
                guard depth > 0 else { break }
                depth -= 1
                if depth == 0, let begin = start {
                    return String(characters[begin...index])
                }
            default:
                break
            }
        }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringList(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { element -> String? in
            if let text = string(element) { return text }
            if let dict = element as? [String: Any] {
                return string(dict["text"]) ?? string(dict["decision"]) ?? string(dict["question"])
            }
            return nil
        }
    }

    /// Themes, tolerant of the shapes models reach for.
    ///
    /// Bounds are the only numbers a draft carries, so they get the strictest
    /// handling here: a theme without a usable start and end cannot be matched
    /// onto a passage and is dropped rather than guessed at. Order is by start
    /// time regardless of the order the model emitted, because downstream
    /// grouping assumes ascending spans.
    private static func themes(_ value: Any?) -> [MeetingNotesTheme] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { element -> MeetingNotesTheme? in
            guard let dict = element as? [String: Any],
                  let title = string(dict["title"]) ?? string(dict["name"]),
                  let start = seconds(dict["startSeconds"] ?? dict["start"]),
                  let end = seconds(dict["endSeconds"] ?? dict["end"]),
                  end > start
            else { return nil }
            return MeetingNotesTheme(
                title: title,
                summary: string(dict["summary"]),
                startSeconds: start,
                endSeconds: end
            )
        }
        .sorted { $0.startSeconds < $1.startSeconds }
    }

    /// A time bound as the model wrote it: a number, or a numeric string.
    private static func seconds(_ value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return TimeInterval(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func actionItems(
        _ value: Any?,
        allowedOwnerLabels: [String]?,
        status: MeetingAudioPayload.Status
    ) -> [MeetingActionItem] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { element -> MeetingActionItem? in
            if let text = string(element) {
                return MeetingActionItem(text: text, owner: nil)
            }
            guard let dict = element as? [String: Any],
                  let text = string(dict["text"]) ?? string(dict["task"]) ?? string(dict["item"])
            else { return nil }
            return MeetingActionItem(
                text: text,
                owner: normalizedOwner(dict["owner"] ?? dict["assignee"],
                                       allowedOwnerLabels: allowedOwnerLabels,
                                       status: status)
            )
        }
    }

    /// The owner gate. Models like to fill an unknown owner with placeholder
    /// prose, and they will happily invent a name that was never in the
    /// payload. Neither is an owner — the contract says never invent one, and
    /// enforcing it here (not in the prompt) is what makes it true (review S4).
    private static func normalizedOwner(
        _ value: Any?,
        allowedOwnerLabels: [String]?,
        status: MeetingAudioPayload.Status
    ) -> String? {
        // No speaker separation means no attribution is possible, whatever the
        // model returned.
        guard status != .transcriptOnly else { return nil }
        guard let owner = string(value) else { return nil }
        let placeholders: Set<String> = [
            "null", "none", "n/a", "na", "unknown", "unassigned", "tbd",
            "not specified", "unspecified", "no owner", "-"
        ]
        guard !placeholders.contains(owner.lowercased()) else { return nil }
        guard let allowed = allowedOwnerLabels else { return owner }
        return allowed.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == owner })
            ? owner
            : nil
    }

    // MARK: - Render

    /// Deterministic markdown for a draft. Empty sections are omitted so a
    /// sparse meeting doesn't render a page of empty headings.
    public static func markdown(for draft: MeetingNotesDraft, title: String?) -> String {
        var lines: [String] = []
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("# \(title)")
            lines.append("")
        }

        let summary = draft.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            lines.append("## Summary")
            lines.append("")
            lines.append(summary)
            lines.append("")
        }

        if !draft.decisions.isEmpty {
            lines.append("## Decisions")
            lines.append("")
            lines.append(contentsOf: draft.decisions.map { "- \($0)" })
            lines.append("")
        }

        if !draft.actionItems.isEmpty {
            lines.append("## Action Items")
            lines.append("")
            lines.append(contentsOf: draft.actionItems.map { item in
                if let owner = item.owner, !owner.isEmpty {
                    return "- [ ] \(item.text) — **\(owner)**"
                }
                return "- [ ] \(item.text)"
            })
            lines.append("")
        }

        if !draft.openQuestions.isEmpty {
            lines.append("## Open Questions")
            lines.append("")
            lines.append(contentsOf: draft.openQuestions.map { "- \($0)" })
            lines.append("")
        }

        if !draft.followUps.isEmpty {
            lines.append("## Follow-ups")
            lines.append("")
            lines.append(contentsOf: draft.followUps.map { "- \($0)" })
            lines.append("")
        }

        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Builds the run to append. `sourceRevision` is the payload revision this
    /// generation consumed — the re-emit rule compares against it later.
    public static func run(
        from draft: MeetingNotesDraft,
        title: String?,
        provider: String,
        model: String?,
        sourceAnnotationRunID: String?,
        sourceRevision: Int
    ) -> MeetingNotesRun {
        MeetingNotesRun(
            sourceAnnotationRunID: sourceAnnotationRunID,
            sourceRevision: sourceRevision,
            provider: provider,
            model: model,
            markdown: markdown(for: draft, title: title),
            summary: draft.summary.isEmpty ? nil : draft.summary,
            decisions: draft.decisions.isEmpty ? nil : draft.decisions,
            actionItems: draft.actionItems.isEmpty ? nil : draft.actionItems,
            themes: draft.themes.isEmpty ? nil : draft.themes,
            status: "success"
        )
    }

    /// A failure is still a run: it records that a generation was attempted
    /// against this revision, and the UI can explain why notes are missing.
    public static func failedRun(
        provider: String,
        model: String?,
        sourceAnnotationRunID: String?,
        sourceRevision: Int,
        error: String
    ) -> MeetingNotesRun {
        MeetingNotesRun(
            sourceAnnotationRunID: sourceAnnotationRunID,
            sourceRevision: sourceRevision,
            provider: provider,
            model: model,
            markdown: "",
            status: "failed",
            error: error
        )
    }
}
