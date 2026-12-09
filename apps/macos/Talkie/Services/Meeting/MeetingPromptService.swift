//
//  MeetingPromptService.swift
//  Talkie
//
//  TLK-039 M4: the app half of meeting detection.
//
//  TalkieAgent notices that a meeting app took the mic and publishes a
//  candidate on `GET /v1/agent/meeting/signals`. This service polls that route
//  and asks the user. It is the only thing standing between a detected meeting
//  and a recording, and the answer is always the user's:
//
//    - a candidate produces a notification, never a `POST /meeting/start`
//    - "Never for this app" is scoped to that bundle ID and undoable in
//      Settings → Meetings
//    - sleep stops the old session at the consent boundary; after wake, a
//      fresh prompt may start a new session, but capture never auto-resumes
//
//  The notification is deliberately half of a co-primary pair: TalkieAgent's
//  menu bar carries the same "meeting detected → start recording" affordance,
//  so a Focus mode that suppresses banners cannot hide the only entry point.
//

import AppKit
import Foundation
import TalkieKit
import UserNotifications

private let log = Log(.audio)

@MainActor
@Observable
final class MeetingPromptService {

    static let shared = MeetingPromptService()

    // MARK: Notification identity

    private enum Category {
        static let detected = "to.talkie.meeting.detected"
        static let ended = "to.talkie.meeting.ended"
        static let wake = "to.talkie.meeting.wake"
        static let autoStopped = "to.talkie.meeting.autoStopped"
    }

    private enum Action {
        static let record = "meeting.record"
        static let notNow = "meeting.notNow"
        static let never = "meeting.never"
        static let stop = "meeting.stop"
        static let keep = "meeting.keep"
    }

    private enum UserInfoKey {
        static let bundleID = "meeting.bundleID"
        static let displayName = "meeting.displayName"
        static let tapBundleIDs = "meeting.tapBundleIDs"
    }

    /// Poll cadence. With the Agent's 2 s sampling and 3 s start debounce this
    /// puts the prompt inside the 10 s acceptance bound.
    private static let pollInterval: TimeInterval = 3

    // MARK: Observable state (read by Settings → Meetings)

    private(set) var latestReport: MeetingSignalReport?
    private(set) var isRecording = false
    private(set) var recordingElapsed: TimeInterval = 0
    private(set) var lastAgentError: String?

    // MARK: Private state

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    /// Candidate IDs already surfaced, so a candidate that stays live across
    /// many polls produces exactly one prompt.
    private var promptedCandidateIDs: Set<String> = []
    /// End signals already surfaced, keyed by candidate ID + end timestamp.
    private var promptedEndKeys: Set<String> = []
    private var lastAutoStopNotice: Date?
    private var settings: MeetingDetectionSettings { MeetingDetectionSettings() }

    private init() {}

    // MARK: - Lifecycle

    func start() {
        registerCategories()

        let timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { _ in
            Task { @MainActor in await MeetingPromptService.shared.poll() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in MeetingPromptService.shared.handleWake() }
        }

        Task { await poll() }
        log.info("Meeting prompt service started", detail: "poll \(Self.pollInterval)s, prompt-only")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    // MARK: - Polling

    private func poll() async {
        guard let report = await fetchSignals() else { return }
        latestReport = report

        let status = await fetchStatus()
        isRecording = status?.state == "recording"
        recordingElapsed = status?.durationSeconds ?? 0

        // A candidate is worth exactly one prompt, and only while nothing is
        // recording — a prompt on top of a live session is noise.
        if let candidate = report.candidate,
           !isRecording,
           settings.shouldPrompt(for: candidate),
           !promptedCandidateIDs.contains(candidate.id) {
            promptedCandidateIDs.insert(candidate.id)
            promptStart(candidate)
        }

        // The meeting app let go of the mic while we are still recording. Ask
        // before the auto-stop bound runs out.
        if isRecording, report.autoStop.armed, let end = report.lastEnded {
            // Same key the Agent snoozes on, so "asked once" and "kept once"
            // describe the same end signal.
            let key = MeetingAutoStopEvaluator.endKey(for: end)
            if !promptedEndKeys.contains(key) {
                promptedEndKeys.insert(key)
                promptEnd(end, boundSeconds: report.autoStop.boundSeconds)
            }
        }

        noticeAutoStop(in: report)
        pruneMemory(against: report)
    }

    /// The Agent stopped a session on the bound. The user must be told, in
    /// plain words, that it happened and why.
    private func noticeAutoStop(in report: MeetingSignalReport) {
        guard let event = report.recentEvents.last(where: { $0.kind == .autoStopped }) else { return }
        guard lastAutoStopNotice.map({ event.at > $0 }) ?? true else { return }
        lastAutoStopNotice = event.at
        post(
            id: "meeting.autoStopped.\(event.at.timeIntervalSince1970)",
            category: Category.autoStopped,
            title: "Meeting recording stopped",
            body: "\(event.displayName) stopped using the microphone, so Talkie ended the recording. It is saved in your library.",
            userInfo: [:]
        )
    }

    /// Candidates and ends that the Agent has forgotten can be forgotten here
    /// too, so the dedupe sets do not grow for the life of the process.
    private func pruneMemory(against report: MeetingSignalReport) {
        if report.candidate == nil, report.pending == nil, promptedCandidateIDs.count > 32 {
            promptedCandidateIDs.removeAll()
        }
        if report.lastEnded == nil, promptedEndKeys.count > 32 {
            promptedEndKeys.removeAll()
        }
    }

    // MARK: - Wake from sleep

    /// Waking never resumes capture. Forget the pre-sleep prompt dedupe and
    /// poll again so an ongoing meeting signal is offered as a fresh start.
    /// If Agent is still finalizing the old session, the regular 3 s poll will
    /// surface the prompt as soon as status becomes idle.
    private func handleWake() {
        guard settings.wakeRepromptEnabled else { return }
        promptedCandidateIDs.removeAll()
        Task { @MainActor in await poll() }
    }

    // MARK: - Prompts

    /// Scope-honest copy: it names the app, states exactly what gets captured,
    /// carries the consent reminder, and points at the undo path.
    private func promptStart(_ candidate: MeetingSignalCandidate) {
        // Shared with TalkieAgent's menu bar (`MeetingConsentCopy`) so the two
        // co-primary start surfaces cannot disclose different things.
        let scopeSentence = MeetingConsentCopy.scopeSentence(for: candidate)
        let evidence = candidate.evidence.first ?? "\(candidate.displayName) is using the microphone"

        post(
            id: "meeting.detected.\(candidate.id)",
            category: Category.detected,
            title: "\(candidate.displayName) is using your mic — in a meeting?",
            body: "\(evidence). \(scopeSentence) \(MeetingConsentCopy.manageHint)",
            userInfo: [
                UserInfoKey.bundleID: candidate.bundleID,
                UserInfoKey.displayName: candidate.displayName,
                UserInfoKey.tapBundleIDs: candidate.tapBundleIDs,
            ]
        )
        log.info("Prompted to record a detected meeting", detail: candidate.displayName)
    }

    /// Copy states exactly what each button does, including what "keep" buys:
    /// the snooze is per end signal, so the recording runs until the user stops
    /// it or the meeting starts and ends again (`MeetingAutoStopEvaluator`).
    private func promptEnd(_ end: MeetingSignalEnd, boundSeconds: TimeInterval) {
        let minutes = max(1, Int((boundSeconds / 60).rounded()))
        post(
            id: "meeting.ended.\(end.candidate.id)",
            category: Category.ended,
            title: "Meeting ended?",
            body: "\(end.candidate.displayName) stopped using the microphone. Talkie will stop recording in about \(minutes) minute\(minutes == 1 ? "" : "s") unless you keep it going. Keep recording and Talkie will not stop on its own until this meeting starts and ends again.",
            userInfo: [UserInfoKey.displayName: end.candidate.displayName]
        )
    }

    private func post(id: String, category: String, title: String, body: String,
                      userInfo: [String: Any]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        content.userInfo = userInfo
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil)
        ) { error in
            if let error { log.warning("Meeting notification failed", detail: "\(error)") }
        }
    }

    // MARK: - Notification categories and responses

    private func registerCategories() {
        let center = UNUserNotificationCenter.current()
        let detected = UNNotificationCategory(
            identifier: Category.detected,
            actions: [
                UNNotificationAction(identifier: Action.record, title: "Record", options: [.foreground]),
                UNNotificationAction(identifier: Action.notNow, title: "Not now", options: []),
                UNNotificationAction(identifier: Action.never, title: "Never for this app", options: []),
            ],
            intentIdentifiers: [], options: [])
        let ended = UNNotificationCategory(
            identifier: Category.ended,
            actions: [
                UNNotificationAction(identifier: Action.stop, title: "Stop and save", options: []),
                UNNotificationAction(identifier: Action.keep, title: "Keep recording", options: []),
            ],
            intentIdentifiers: [], options: [])
        let wake = UNNotificationCategory(
            identifier: Category.wake,
            actions: [
                UNNotificationAction(identifier: Action.keep, title: "Keep recording", options: []),
                UNNotificationAction(identifier: Action.stop, title: "Stop and save", options: []),
            ],
            intentIdentifiers: [], options: [])
        let autoStopped = UNNotificationCategory(
            identifier: Category.autoStopped, actions: [], intentIdentifiers: [], options: [])

        // Merge rather than replace: other features own categories too.
        center.getNotificationCategories { existing in
            let mine = [detected, ended, wake, autoStopped]
            let mineIDs = Set(mine.map(\.identifier))
            let merged = existing.filter { !mineIDs.contains($0.identifier) }.union(mine)
            center.setNotificationCategories(merged)
        }
    }

    /// Called from `AppDelegate.userNotificationCenter(_:didReceive:…)`.
    /// Returns true when this service owned the notification.
    @discardableResult
    func handleNotificationResponse(_ response: UNNotificationResponse) -> Bool {
        let category = response.notification.request.content.categoryIdentifier
        guard [Category.detected, Category.ended, Category.wake, Category.autoStopped]
            .contains(category) else { return false }

        let userInfo = response.notification.request.content.userInfo
        let bundleID = userInfo[UserInfoKey.bundleID] as? String
        let tapBundleIDs = userInfo[UserInfoKey.tapBundleIDs] as? [String] ?? []

        switch response.actionIdentifier {
        case Action.record:
            Task { await startRecording(bundleID: bundleID, tapBundleIDs: tapBundleIDs) }
        case Action.never:
            if let bundleID {
                settings.setPreference(.never, for: bundleID)
                log.info("Meeting detection suppressed for an app", detail: bundleID)
            }
        case Action.stop:
            Task { await stopRecording() }
        case Action.keep:
            // Keeping means the end signal must stop counting down. The Agent
            // snoozes it; re-arming only happens on a fresh end signal.
            Task { await keepRecording() }
        default:
            // "Not now", a tap, or a dismiss. Nothing happens, which is the
            // whole point of a prompt-only contract.
            break
        }
        return true
    }

    // MARK: - Agent calls

    /// The only place this service starts a recording, and it is only ever
    /// reached from an explicit user action on a notification.
    func startRecording(bundleID: String?, tapBundleIDs: [String]) async {
        var body: [String: Any] = ["scope": "processes"]
        let scope = tapBundleIDs.isEmpty ? [bundleID].compactMap { $0 } : tapBundleIDs
        guard !scope.isEmpty else {
            log.warning("Meeting start skipped: no scope for the candidate")
            return
        }
        body["bundleIDs"] = scope
        _ = await postAgent(path: "/meeting/start", body: body)
        await poll()
    }

    /// Global-scope start from a UI affordance with no detected candidate.
    func startRecordingGlobalScope() async {
        _ = await postAgent(path: "/meeting/start", body: [:])
        await poll()
    }

    func stopRecording() async {
        _ = await postAgent(path: "/meeting/stop", body: [:])
        await poll()
    }

    func discardRecording() async {
        _ = await postAgent(path: "/meeting/discard", body: [:])
        await poll()
    }

    /// "Keep recording" has to keep the recording (TLK-039 review B1).
    ///
    /// The Agent owns the auto-stop bound, so keeping is a round trip: the
    /// snooze disarms auto-stop for the end signal the user was answering, and
    /// only a new end cycle (the meeting resumes, then ends again) can arm it
    /// again. Failing quietly here would be the original bug, so a failed call
    /// is logged and surfaced on the settings screen.
    func keepRecording() async {
        let kept = await postAgent(path: "/meeting/keep", body: [:])
        if kept {
            log.info("Meeting auto-stop snoozed", detail: "user kept the recording")
        } else {
            log.error("Meeting keep failed — auto-stop may still be armed")
        }
        await poll()
    }

    // MARK: - Transport

    struct SessionStatus: Decodable {
        var state: String
        var sessionId: String?
        var durationSeconds: Double?
        var micPacketCount: Int?
        var tapPacketCount: Int?
        var tapScope: String?
    }

    private static func agentURL(_ path: String) -> URL {
        TalkieNetworkEndpoints.loopbackHTTP(port: TalkieNetworkPorts.agentHTTP,
                                            path: "/v1/agent\(path)")
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func fetchSignals() async -> MeetingSignalReport? {
        await get(MeetingSignalReport.self, path: "/meeting/signals")
    }

    private func fetchStatus() async -> SessionStatus? {
        await get(SessionStatus.self, path: "/meeting/status")
    }

    private func get<T: Decodable>(_ type: T.Type, path: String) async -> T? {
        var request = URLRequest(url: Self.agentURL(path))
        request.timeoutInterval = 5
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let value = try Self.decoder.decode(T.self, from: data)
            lastAgentError = nil
            return value
        } catch {
            // The Agent not being up is an ordinary state, not an incident:
            // record it for the settings surface and stay quiet in the log.
            lastAgentError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    private func postAgent(path: String, body: [String: Any]) async -> Bool {
        var request = URLRequest(url: Self.agentURL(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let token = try TalkieAgentControlToken.read()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } catch {
            log.error("Meeting agent authorization unavailable", detail: "\(path): \(error)")
            lastAgentError = error.localizedDescription
            return false
        }
        request.httpBody = body.isEmpty ? Data("{}".utf8)
                                        : (try? JSONSerialization.data(withJSONObject: body))
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                log.error("Meeting agent call failed", detail: "\(path) -> HTTP \(code)")
                lastAgentError = "HTTP \(code)"
                return false
            }
            log.info("Meeting agent call succeeded", detail: path)
            lastAgentError = nil
            return true
        } catch {
            log.error("Meeting agent call failed", detail: "\(path): \(error)")
            lastAgentError = error.localizedDescription
            return false
        }
    }

    // MARK: - Formatting

    /// Turns the Agent's tap-scope description ("System audio (us.zoom.xos)")
    /// into a phrase a notification can say out loud: "your mic and Zoom".
    /// Falls back to "this meeting" rather than guessing.
    static func scopePhrase(_ tapScope: String?) -> String {
        guard let tapScope,
              let open = tapScope.firstIndex(of: "("),
              let close = tapScope.lastIndex(of: ")"),
              open < close
        else { return "this meeting" }

        let inner = String(tapScope[tapScope.index(after: open)..<close])
        if inner.localizedCaseInsensitiveContains("all processes") {
            return "your mic and every meeting app on this Mac"
        }
        var names: [String] = []
        for raw in inner.split(separator: ",") {
            let bundleID = raw.trimmingCharacters(in: .whitespaces)
            guard !bundleID.isEmpty else { continue }
            let name = MeetingAppCatalog.default.descriptor(forBundleID: bundleID)?.displayName ?? bundleID
            if !names.contains(name) { names.append(name) }
        }
        guard !names.isEmpty else { return "this meeting" }
        return "your mic and \(names.joined(separator: ", "))"
    }

    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}
