//
//  TabSystemPromptSource.swift
//  Talkie
//
//  Ownership of the system prompt stored by a console tab definition.
//

import Foundation

enum TabSystemPromptSource: String, Hashable, Sendable {
    case custom
    case talkieAgent = "talkie-agent"
}
