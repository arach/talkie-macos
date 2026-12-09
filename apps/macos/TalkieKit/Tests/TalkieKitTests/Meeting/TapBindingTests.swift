//
//  TapBindingTests.swift
//  TalkieKitTests
//
//  TLK-039 Lane A: the arm → bind → lose → rebind transition table for a
//  process-scoped system-audio tap. `MeetingTapBinding` is a pure value type,
//  so the whole state machine is exercised here with no Core Audio, no audio
//  hardware, and no TCC grant.
//
//  The property under test throughout: a scoped tap NEVER widens. There is no
//  input sequence that takes the machine to a global tap — the worst case is
//  `.armed`/`.lost`, which records nothing rather than recording everything.
//

#if os(macOS)
import CoreAudio
import Foundation
import Testing
@testable import TalkieKit

@Suite("MeetingTapBinding")
struct TapBindingTests {

    private static let scope = ["com.talkie.spike.meeting-tap"]

    private func machine(_ bundleIDs: [String] = TapBindingTests.scope) -> MeetingTapBinding {
        MeetingTapBinding(feed: .remoteMix, bundleIDs: bundleIDs)
    }

    // MARK: - Binding immediately (the process is already live)

    @Test("A live process at start binds immediately with no event")
    func liveProcessBindsImmediately() {
        var binding = machine()
        let transition = binding.observe(resolved: [11, 12], at: 100, trigger: "start")

        #expect(transition.phase == .bound)
        #expect(transition.effect == .bind)
        #expect(transition.objectIDs == [11, 12])
        // The ordinary case is the manifest's baseline, not an incident.
        #expect(transition.event == nil)
        #expect(binding.phase == .bound)
        #expect(binding.rebindCount == 0)
        #expect(binding.recoveryCount == 0)
    }

    @Test("A steady scope produces no further work")
    func steadyScopeIsInert() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")

        for tick in 1...5 {
            let transition = binding.observe(resolved: [11], at: 100 + Double(tick), trigger: "poll")
            #expect(transition.isInert)
            #expect(transition.effect == .none)
        }
        #expect(binding.rebindCount == 0)
    }

    @Test("Resolution order does not count as a scope change")
    func resolutionOrderIsIgnored() {
        var binding = machine()
        _ = binding.observe(resolved: [11, 12, 13], at: 100, trigger: "start")

        // FINDINGS 13: one bundle ID can resolve to several helper objects; the
        // enumeration order is not stable and must not force a rebind.
        let transition = binding.observe(resolved: [13, 11, 12], at: 101, trigger: "process-list")
        #expect(transition.isInert)
        #expect(binding.rebindCount == 0)
    }

    // MARK: - Arming (the reason this machine exists)

    @Test("No process at start arms the scope instead of failing or widening")
    func startWithNoProcessArms() {
        var binding = machine()
        let transition = binding.observe(resolved: [], at: 100, trigger: "start")

        #expect(transition.phase == .armed)
        // Critically: no chain is built, and nothing tells the caller to build
        // a global one.
        #expect(transition.effect == .none)
        #expect(transition.objectIDs.isEmpty)
        #expect(transition.event?.kind == .feedLost)
        #expect(transition.event?.feed == .remoteMix)
        #expect(transition.event?.detail.contains("armed") == true)
        #expect(binding.isWaitingForProcess)
    }

    @Test("Arming reports once, not on every poll")
    func armingIsReportedOnce() {
        var binding = machine()
        _ = binding.observe(resolved: [], at: 100, trigger: "start")

        for tick in 1...10 {
            let transition = binding.observe(resolved: [], at: 100 + Double(tick), trigger: "poll")
            #expect(transition.isInert)
            #expect(transition.phase == .armed)
        }
    }

    @Test("The armed tap binds when the process finally makes a sound")
    func armedTapBindsOnArrival() {
        var binding = machine()
        _ = binding.observe(resolved: [], at: 100, trigger: "start")

        let transition = binding.observe(resolved: [42], at: 107, trigger: "process-list")
        #expect(transition.phase == .bound)
        #expect(transition.effect == .bind)
        #expect(transition.objectIDs == [42])
        #expect(transition.event?.kind == .feedRecovered)
        #expect(transition.event?.atHostSeconds == 107)
        #expect(binding.boundObjectIDs == [42])
        #expect(binding.recoveryCount == 1)
        #expect(!binding.isWaitingForProcess)
    }

    // MARK: - Losing and rebinding

    @Test("A vanished process unbinds the chain and keeps the scope armed")
    func vanishedProcessUnbinds() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")

        let transition = binding.observe(resolved: [], at: 130, trigger: "process-list")
        #expect(transition.phase == .lost)
        #expect(transition.effect == .unbind)
        #expect(transition.event?.kind == .feedLost)
        #expect(binding.boundObjectIDs.isEmpty)
        #expect(binding.isWaitingForProcess)
    }

    @Test("Loss is reported once while the process stays away")
    func lossIsReportedOnce() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")
        _ = binding.observe(resolved: [], at: 130, trigger: "process-list")

        for tick in 1...8 {
            let transition = binding.observe(resolved: [], at: 130 + Double(tick), trigger: "poll")
            #expect(transition.isInert)
        }
    }

    @Test("A restarted helper rebinds under its new object ID")
    func restartedHelperRebinds() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")
        _ = binding.observe(resolved: [], at: 130, trigger: "process-list")

        // FINDINGS 11: the returning process is a *new* object, never the old one.
        let transition = binding.observe(resolved: [99], at: 134, trigger: "process-list")
        #expect(transition.phase == .bound)
        #expect(transition.effect == .rebind)
        #expect(transition.objectIDs == [99])
        #expect(transition.event?.kind == .feedRecovered)
        #expect(binding.rebindCount == 1)
        #expect(binding.recoveryCount == 1)
    }

    @Test("A scope that moves without going away rebinds as tapRebound")
    func liveScopeChangeRebinds() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")

        // A second Chrome helper opens a stream: the tap must cover both.
        let transition = binding.observe(resolved: [11, 12], at: 118, trigger: "process-list")
        #expect(transition.effect == .rebind)
        #expect(transition.event?.kind == .tapRebound)
        #expect(transition.objectIDs == [11, 12])
        #expect(binding.rebindCount == 1)
        // No loss happened, so this is not a recovery.
        #expect(binding.recoveryCount == 0)
    }

    @Test("Repeated exit/return cycles keep counting rebinds")
    func repeatedCyclesAccumulate() {
        var binding = machine()
        _ = binding.observe(resolved: [1], at: 100, trigger: "start")

        var objectID: AudioObjectID = 1
        for cycle in 1...4 {
            let away = binding.observe(resolved: [], at: 100 + Double(cycle) * 10, trigger: "process-list")
            #expect(away.effect == .unbind)
            objectID += 1
            let back = binding.observe(resolved: [objectID], at: 105 + Double(cycle) * 10, trigger: "process-list")
            #expect(back.effect == .rebind)
        }
        #expect(binding.rebindCount == 4)
        #expect(binding.recoveryCount == 4)
        #expect(binding.phase == .bound)
        #expect(binding.boundObjectIDs == [5])
    }

    // MARK: - Failure to bind

    @Test("A refused bind drops back to lost and reports once")
    func refusedBindReportsOnce() {
        var binding = machine()
        let start = binding.observe(resolved: [11], at: 100, trigger: "start")
        #expect(start.effect == .bind)

        let failure = binding.bindFailed(at: 100, reason: "tapCreationFailed(-4)")
        #expect(failure.phase == .lost)
        #expect(failure.effect == .none)
        #expect(failure.event?.kind == .feedLost)
        #expect(failure.event?.detail.contains("tapCreationFailed") == true)

        // Still armed for the scope: the next arrival gets another attempt,
        // and a second consecutive failure does not spam the manifest.
        let retry = binding.observe(resolved: [12], at: 110, trigger: "process-list")
        #expect(retry.effect == .rebind)
        let secondFailure = binding.bindFailed(at: 110, reason: "tapCreationFailed(-4)")
        #expect(secondFailure.event == nil)
        #expect(secondFailure.phase == .lost)
    }

    // MARK: - Invariants

    @Test("No input sequence ever produces an empty-scope bind")
    func scopeNeverWidens() {
        var binding = machine()
        let sequences: [[AudioObjectID]] = [[], [1], [], [], [2, 3], [3, 2], [], [4], [4], []]

        for (index, resolved) in sequences.enumerated() {
            let transition = binding.observe(resolved: resolved, at: 100 + Double(index), trigger: "fuzz")
            if transition.effect == .bind || transition.effect == .rebind {
                #expect(!transition.objectIDs.isEmpty)
                #expect(transition.objectIDs == resolved)
            }
            #expect(binding.bundleIDs == Self.scope)
        }
    }

    @Test("Reset returns to idle and forgets the binding, keeping the scope")
    func resetReturnsToIdle() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")
        _ = binding.observe(resolved: [11, 12], at: 110, trigger: "poll")
        #expect(binding.rebindCount == 1)

        binding.reset()
        #expect(binding.phase == .idle)
        #expect(binding.boundObjectIDs.isEmpty)
        #expect(binding.rebindCount == 0)
        #expect(binding.bundleIDs == Self.scope)

        // A fresh start over the same scope behaves like a first start.
        let transition = binding.observe(resolved: [11], at: 200, trigger: "start")
        #expect(transition.effect == .bind)
        #expect(transition.event == nil)
    }

    @Test("Reset can restate the scope for a start(scope:) override")
    func resetCanRestateScope() {
        var binding = machine()
        binding.reset(bundleIDs: ["us.zoom.xos"])
        #expect(binding.bundleIDs == ["us.zoom.xos"])

        let transition = binding.observe(resolved: [], at: 100, trigger: "start")
        #expect(transition.event?.detail.contains("us.zoom.xos") == true)
    }

    @Test("unbind() clears the binding silently for stop()")
    func unbindIsSilent() {
        var binding = machine()
        _ = binding.observe(resolved: [11], at: 100, trigger: "start")
        binding.unbind()
        #expect(binding.phase == .idle)
        #expect(binding.boundObjectIDs.isEmpty)
    }
}
#endif
