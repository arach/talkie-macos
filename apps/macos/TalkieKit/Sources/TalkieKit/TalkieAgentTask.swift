//
//  TalkieAgentTask.swift
//  TalkieKit
//
//  A short piece of work handed to the Talkie agent: Compose revisions, the
//  command menu's ask, workflow steps. The app sends a task and gets text
//  back. The agent runs it in an agent session on a harness found on this
//  Mac, then a saved key, then Apple's on-device model. `harness`, `model`
//  and `effort` pin the runtime when the user picked one; otherwise the
//  routing rules decide.
//

import Foundation

public struct TalkieAgentTask: Codable, Sendable {
    /// What the task is for, matched by routing rules (e.g. "compose").
    public let kind: String
    public let prompt: String
    public let system: String?
    /// Runtime-catalog ids ("claude", "claude-opus-5-5", "medium"); nil lets
    /// the routing rules and catalog defaults pick.
    public let harness: String?
    public let model: String?
    public let effort: String?

    public init(
        kind: String,
        prompt: String,
        system: String? = nil,
        harness: String? = nil,
        model: String? = nil,
        effort: String? = nil
    ) {
        self.kind = kind
        self.prompt = prompt
        self.system = system
        self.harness = harness
        self.model = model
        self.effort = effort
    }
}

public struct TalkieAgentTaskResult: Codable, Sendable {
    public let text: String
    public let routing: Routing

    public init(text: String, routing: Routing) {
        self.text = text
        self.routing = routing
    }

    /// How the agent routed the task, as recorded in its routing log.
    public struct Routing: Codable, Sendable {
        public let rule: Int
        public let route: String
        public let answeredBy: String?
        public let ms: Int
        /// The harness that failed before the agent fell back ("Claude Code").
        public let failed: String?
        /// Set when a fallback answered: "OpenAI key failed; answered
        /// on-device". Show it beside the result.
        public let note: String?

        public init(rule: Int, route: String, answeredBy: String?, ms: Int, failed: String? = nil, note: String? = nil) {
            self.rule = rule
            self.route = route
            self.answeredBy = answeredBy
            self.ms = ms
            self.failed = failed
            self.note = note
        }
    }
}
