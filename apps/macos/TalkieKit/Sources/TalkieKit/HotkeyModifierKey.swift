//
//  HotkeyModifierKey.swift
//  TalkieKit
//
//  A single physical modifier key that can act as a hotkey on its own —
//  "hold right ⌥ to talk".
//
//  Carbon's RegisterEventHotKey cannot express these: it needs a non-modifier
//  keycode, so a bare modifier has no registration. Bindings that use one are
//  recognized by the agent's modifier gesture monitor instead, which watches
//  flagsChanged events and therefore sees the physical key.
//
//  Left and right are distinct keys: right ⌥ can talk while left ⌥ keeps
//  producing accents and symbols.
//

import Carbon.HIToolbox
import Foundation

public enum HotkeyModifierKey: String, Codable, CaseIterable, Sendable {
    case leftCommand
    case rightCommand
    case leftOption
    case rightOption
    case leftControl
    case rightControl
    case leftShift
    case rightShift
    case fn

    /// Hardware keycode (kVK_*) of the physical key.
    public var keyCode: UInt16 {
        switch self {
        case .leftCommand: return 55
        case .rightCommand: return 54
        case .leftOption: return 58
        case .rightOption: return 61
        case .leftControl: return 59
        case .rightControl: return 62
        case .leftShift: return 56
        case .rightShift: return 60
        case .fn: return 63
        }
    }

    /// The Carbon modifier this key sets. Used to spot chord bindings that
    /// would swallow the same key. Fn has no Carbon flag.
    public var carbonFlag: UInt32 {
        switch self {
        case .leftCommand, .rightCommand: return UInt32(cmdKey)
        case .leftOption, .rightOption: return UInt32(optionKey)
        case .leftControl, .rightControl: return UInt32(controlKey)
        case .leftShift, .rightShift: return UInt32(shiftKey)
        case .fn: return 0
        }
    }

    public var displayString: String {
        switch self {
        case .leftCommand: return "Left ⌘"
        case .rightCommand: return "Right ⌘"
        case .leftOption: return "Left ⌥"
        case .rightOption: return "Right ⌥"
        case .leftControl: return "Left ⌃"
        case .rightControl: return "Right ⌃"
        case .leftShift: return "Left ⇧"
        case .rightShift: return "Right ⇧"
        case .fn: return "Fn"
        }
    }

    /// True for the right-hand twin of a paired key.
    public var isRightSide: Bool {
        switch self {
        case .rightCommand, .rightOption, .rightControl, .rightShift: return true
        default: return false
        }
    }

    public static func from(keyCode: UInt16) -> HotkeyModifierKey? {
        allCases.first { $0.keyCode == keyCode }
    }
}

#if canImport(AppKit)
import AppKit

public extension HotkeyModifierKey {
    /// The NSEvent flag this key raises while held.
    var nsModifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .leftCommand, .rightCommand: return .command
        case .leftOption, .rightOption: return .option
        case .leftControl, .rightControl: return .control
        case .leftShift, .rightShift: return .shift
        case .fn: return .function
        }
    }

    /// Every flag a modifier key can raise, for "is another modifier held" checks.
    static var nsModifierMask: NSEvent.ModifierFlags {
        [.command, .option, .control, .shift, .function]
    }
}
#endif
