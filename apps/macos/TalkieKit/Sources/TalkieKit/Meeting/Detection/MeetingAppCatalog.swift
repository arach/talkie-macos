//
//  MeetingAppCatalog.swift
//  TalkieKit
//
//  TLK-039 M4 detection: which apps count as meeting apps, and what holding
//  the mic in one of them means.
//
//  Pure logic. Nothing here touches CoreAudio or AppKit — the Agent-side
//  `MeetingSignalMonitor` samples the world and hands snapshots in here, and
//  the Talkie app reads the same catalog to render the per-app preference list.
//
//  FINDINGS 13 (see AudioProcessRegistry): Chrome rides one audio helper for
//  every tab, so the mic-holding process may be `com.google.Chrome.helper`
//  rather than the app itself. Matching is therefore substring-based, longest
//  match wins, so `com.microsoft.teams2` never gets misread as legacy Teams.
//

import Foundation

// MARK: - Descriptor

/// One meeting-capable app, its display name, and what "in a call" looks like.
public struct MeetingAppDescriptor: Codable, Sendable, Equatable, Identifiable, Hashable {

    /// How much a mic grab by this app means.
    public enum Kind: String, Codable, Sendable {
        /// A meeting client. Holding the mic is a strong meeting signal.
        case dedicated
        /// A browser. Holding the mic is a candidate, never a certainty — and
        /// the capture scope honestly includes the browser's other tabs.
        case browser
    }

    public var bundleID: String
    public var displayName: String
    public var kind: Kind
    /// Helper processes whose presence means the app is actually *in* a call
    /// rather than merely launched (Zoom's `CptHost`). Matched against both
    /// running bundle IDs and running executable names.
    public var inCallHelperIdentifiers: [String]
    /// Bundle-ID substrings handed to the process-scoped tap when recording
    /// this app. Usually just `bundleID`, but Teams ships under two IDs.
    public var tapBundleIDs: [String]

    public var id: String { bundleID }

    public init(bundleID: String,
                displayName: String,
                kind: Kind,
                inCallHelperIdentifiers: [String] = [],
                tapBundleIDs: [String]? = nil) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.kind = kind
        self.inCallHelperIdentifiers = inCallHelperIdentifiers
        self.tapBundleIDs = tapBundleIDs ?? [bundleID]
    }
}

// MARK: - Confidence

/// How sure the monitor is that a mic grab is a meeting. Ordered so a rising
/// confidence on an already-active candidate can be detected.
public enum MeetingSignalConfidence: String, Codable, Sendable, CaseIterable, Comparable {
    /// A browser holds the mic and is otherwise quiet.
    case possible
    /// A browser holds the mic and is also producing audio.
    case likely
    /// A dedicated meeting client holds the mic.
    case strong
    /// A dedicated client holds the mic and its in-call helper is running.
    case confirmed

    private var rank: Int {
        switch self {
        case .possible: return 0
        case .likely: return 1
        case .strong: return 2
        case .confirmed: return 3
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

// MARK: - Snapshot input

/// One row of the audio process table, flattened so the state machine has no
/// CoreAudio dependency and stays testable on any platform.
public struct MeetingAudioProcessSample: Codable, Sendable, Equatable, Hashable {
    public var bundleID: String
    public var pid: Int32
    /// Stream-open flag, never an audibility signal (FINDINGS 15).
    public var isRunningInput: Bool
    /// Stream-open flag, never an audibility signal (FINDINGS 15).
    public var isRunningOutput: Bool

    public init(bundleID: String, pid: Int32, isRunningInput: Bool, isRunningOutput: Bool) {
        self.bundleID = bundleID
        self.pid = pid
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// Everything the monitor observed in one sampling pass.
public struct MeetingSignalSnapshot: Sendable, Equatable {
    public var at: Date
    /// `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default input.
    /// Evidence and a cheap trigger — not a gate, because a meeting app can
    /// hold a non-default input device.
    public var micInUse: Bool
    public var audioProcesses: [MeetingAudioProcessSample]
    /// `NSWorkspace.runningApplications` bundle identifiers.
    public var runningBundleIDs: Set<String>
    /// Executable names of running applications, for helpers that ship without
    /// a distinct bundle ID (`CptHost`).
    public var runningExecutableNames: Set<String>

    public init(at: Date,
                micInUse: Bool,
                audioProcesses: [MeetingAudioProcessSample],
                runningBundleIDs: Set<String> = [],
                runningExecutableNames: Set<String> = []) {
        self.at = at
        self.micInUse = micInUse
        self.audioProcesses = audioProcesses
        self.runningBundleIDs = runningBundleIDs
        self.runningExecutableNames = runningExecutableNames
    }
}

// MARK: - Candidate

/// A classified "this looks like a meeting" observation. Emitting one never
/// starts a recording: it only earns the right to ask the user.
public struct MeetingSignalCandidate: Codable, Sendable, Equatable, Identifiable {
    /// Stable across the life of one candidate so the app can tell "still the
    /// same meeting" from "a new one", without carrying UUID identity through
    /// value-equality tests.
    public var id: String
    public var bundleID: String
    public var displayName: String
    public var kind: MeetingAppDescriptor.Kind
    public var confidence: MeetingSignalConfidence
    /// Human-readable reasons, surfaced verbatim in the prompt's evidence line.
    public var evidence: [String]
    /// Scope to hand `POST /meeting/start` if the user says yes.
    public var tapBundleIDs: [String]
    public var detectedAt: Date

    public init(id: String? = nil,
                bundleID: String,
                displayName: String,
                kind: MeetingAppDescriptor.Kind,
                confidence: MeetingSignalConfidence,
                evidence: [String],
                tapBundleIDs: [String],
                detectedAt: Date) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.kind = kind
        self.confidence = confidence
        self.evidence = evidence
        self.tapBundleIDs = tapBundleIDs
        self.detectedAt = detectedAt
        self.id = id ?? Self.makeID(bundleID: bundleID, detectedAt: detectedAt)
    }

    public static func makeID(bundleID: String, detectedAt: Date) -> String {
        "\(bundleID)#\(Int(detectedAt.timeIntervalSince1970.rounded()))"
    }
}

/// A candidate that stopped holding the mic long enough to count as over.
public struct MeetingSignalEnd: Codable, Sendable, Equatable {
    public var candidate: MeetingSignalCandidate
    /// First sample where the app no longer held the mic.
    public var signalLostAt: Date
    /// When the end debounce elapsed and the end became official.
    public var endedAt: Date

    public init(candidate: MeetingSignalCandidate, signalLostAt: Date, endedAt: Date) {
        self.candidate = candidate
        self.signalLostAt = signalLostAt
        self.endedAt = endedAt
    }
}

// MARK: - Consent copy

/// The one place the "what gets captured" sentences live.
///
/// TLK-039 review B2: the notification and the menu bar are co-primary start
/// surfaces, so both owe the user the same disclosure. Two copies of a consent
/// sentence drift; this is one copy, read by `MeetingPromptService` (Talkie) and
/// `MeetingMenuController` (TalkieAgent). The native status menu keeps the
/// sentence on the Start item's tooltip rather than as a wrapped caption.
/// Wording matches the spec's consent section verbatim — edit it here or nowhere.
public enum MeetingConsentCopy {

    /// Scope sentence for a detected candidate. Browsers state the tab caveat.
    public static func scopeSentence(for candidate: MeetingSignalCandidate) -> String {
        scopeSentence(displayName: candidate.displayName, kind: candidate.kind)
    }

    public static func scopeSentence(displayName: String,
                                     kind: MeetingAppDescriptor.Kind) -> String {
        switch kind {
        case .dedicated:
            return "Recording captures your mic and \(displayName)'s audio (everyone on the call). Make sure participants know."
        case .browser:
            return "Recording captures your mic and \(displayName)'s audio, which may include other tabs. Make sure participants know."
        }
    }

    /// Scope sentence for a start with no detected app behind it: the menu-bar
    /// "Start Meeting Recording" item and the Settings global-scope button.
    public static let globalScopeSentence =
        "Recording captures your mic and the audio of any meeting app on this Mac. Make sure participants know."

    /// Where the user undoes any of it. Appended to notification bodies.
    public static let manageHint = "Manage in Settings → Meetings."

    /// What "Never for this app" actually suppresses, stated at its true
    /// breadth (TLK-039 review S4): a browser entry silences every meeting in
    /// that browser, not just the pattern the prompt named.
    public static func suppressionBreadth(for kind: MeetingAppDescriptor.Kind) -> String {
        switch kind {
        case .dedicated:
            return "Silences every meeting detected in this app."
        case .browser:
            return "Silences every meeting detected in this browser, in any tab."
        }
    }
}

// MARK: - Catalog

/// The meeting-app table plus the classification rule over it.
public struct MeetingAppCatalog: Sendable, Equatable {

    public var descriptors: [MeetingAppDescriptor]

    public init(descriptors: [MeetingAppDescriptor]) {
        self.descriptors = descriptors
    }

    /// The shipped table. Browsers are in because Meet, Teams-for-web and
    /// Zoom-in-browser all live there; the UX copy owns scope honesty.
    public static let `default` = MeetingAppCatalog(descriptors: [
        MeetingAppDescriptor(
            bundleID: "us.zoom.xos",
            displayName: "Zoom",
            kind: .dedicated,
            inCallHelperIdentifiers: ["us.zoom.xos.CptHost", "CptHost"]
        ),
        MeetingAppDescriptor(
            bundleID: "com.microsoft.teams2",
            displayName: "Microsoft Teams",
            kind: .dedicated,
            tapBundleIDs: ["com.microsoft.teams2"]
        ),
        MeetingAppDescriptor(
            bundleID: "com.microsoft.teams",
            displayName: "Microsoft Teams (classic)",
            kind: .dedicated
        ),
        MeetingAppDescriptor(
            bundleID: "Cisco-Systems.Spark",
            displayName: "Webex",
            kind: .dedicated
        ),
        MeetingAppDescriptor(
            bundleID: "com.apple.FaceTime",
            displayName: "FaceTime",
            kind: .dedicated
        ),
        MeetingAppDescriptor(
            bundleID: "com.tinyspeck.slackmacgap",
            displayName: "Slack",
            kind: .dedicated
        ),
        MeetingAppDescriptor(
            bundleID: "com.google.Chrome",
            displayName: "Google Chrome",
            kind: .browser
        ),
        MeetingAppDescriptor(
            bundleID: "com.apple.Safari",
            displayName: "Safari",
            kind: .browser
        ),
        MeetingAppDescriptor(
            bundleID: "org.mozilla.firefox",
            displayName: "Firefox",
            kind: .browser
        ),
        MeetingAppDescriptor(
            bundleID: "company.thebrowser.Browser",
            displayName: "Arc",
            kind: .browser
        ),
        MeetingAppDescriptor(
            bundleID: "com.brave.Browser",
            displayName: "Brave",
            kind: .browser
        ),
        MeetingAppDescriptor(
            bundleID: "com.microsoft.edgemac",
            displayName: "Microsoft Edge",
            kind: .browser
        ),
    ])

    /// Longest-match lookup: an audio process bundle ID of
    /// `com.google.Chrome.helper` resolves to Chrome, and `com.microsoft.teams2`
    /// resolves to Teams 2 rather than the classic entry it also contains.
    public func descriptor(forBundleID bundleID: String) -> MeetingAppDescriptor? {
        guard !bundleID.isEmpty else { return nil }
        return descriptors
            .filter { bundleID.localizedCaseInsensitiveContains($0.bundleID) }
            .max { $0.bundleID.count < $1.bundleID.count }
    }

    /// Classifies one sampling pass into candidates, best first.
    ///
    /// The rule is deliberately narrow: a candidate requires a catalogued app
    /// to actually hold a mic input stream. A launched-but-idle Zoom is not a
    /// meeting, and a browser playing a video is not a meeting either.
    public func classify(_ snapshot: MeetingSignalSnapshot) -> [MeetingSignalCandidate] {
        var byBundle: [String: MeetingSignalCandidate] = [:]

        for process in snapshot.audioProcesses where process.isRunningInput {
            guard let app = descriptor(forBundleID: process.bundleID) else { continue }

            let audioActive = snapshot.audioProcesses.contains {
                $0.isRunningOutput && descriptor(forBundleID: $0.bundleID)?.bundleID == app.bundleID
            }
            let helper = matchedHelper(for: app, in: snapshot)

            let confidence: MeetingSignalConfidence
            switch app.kind {
            case .dedicated:
                confidence = helper == nil ? .strong : .confirmed
            case .browser:
                confidence = audioActive ? .likely : .possible
            }

            var evidence: [String] = ["\(app.displayName) is using the microphone"]
            if snapshot.micInUse { evidence.append("microphone is live") }
            if audioActive { evidence.append("\(app.displayName) is playing audio") }
            if let helper { evidence.append("in-call helper running (\(helper))") }

            let candidate = MeetingSignalCandidate(
                bundleID: app.bundleID,
                displayName: app.displayName,
                kind: app.kind,
                confidence: confidence,
                evidence: evidence,
                tapBundleIDs: app.tapBundleIDs,
                detectedAt: snapshot.at
            )

            // One app can own several audio processes (FINDINGS 13); keep the
            // most confident reading of it.
            if let existing = byBundle[app.bundleID], existing.confidence >= confidence { continue }
            byBundle[app.bundleID] = candidate
        }

        // Deterministic order: confidence desc, then bundle ID, so a tie never
        // flaps the active candidate between polls.
        return byBundle.values.sorted {
            $0.confidence == $1.confidence ? $0.bundleID < $1.bundleID : $0.confidence > $1.confidence
        }
    }

    /// The in-call helper identifier observed for this app, if any.
    public func matchedHelper(for descriptor: MeetingAppDescriptor,
                              in snapshot: MeetingSignalSnapshot) -> String? {
        for identifier in descriptor.inCallHelperIdentifiers {
            if snapshot.runningBundleIDs.contains(where: { $0.localizedCaseInsensitiveContains(identifier) }) {
                return identifier
            }
            if snapshot.runningExecutableNames.contains(where: { $0.localizedCaseInsensitiveCompare(identifier) == .orderedSame }) {
                return identifier
            }
            if snapshot.audioProcesses.contains(where: { $0.bundleID.localizedCaseInsensitiveContains(identifier) }) {
                return identifier
            }
        }
        return nil
    }
}
