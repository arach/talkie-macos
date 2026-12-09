//
//  AudioProcessRegistry.swift
//  TalkieKit
//
//  TLK-039 capture: the audio process table behind a process-scoped tap.
//
//  FINDINGS 1: `kAudioHardwarePropertyProcessObjectList` plus per-object PID /
//  bundle ID / IsRunningInput / IsRunningOutput reads work with no TCC grant.
//  FINDINGS 11: a process that is not currently registered with the audio
//  system has no process object at all, so `TranslatePIDToProcessObject`
//  fails — resolution happens at tap time and tolerates absence.
//  FINDINGS 13: Chrome rides one audio helper for every tab, so a bundle-ID
//  match can legitimately return several objects for one app.
//  FINDINGS 15: IsRunningInput/Output mean "stream open", never "audible".
//

#if os(macOS)
import CoreAudio
import Foundation

// MARK: - Property helpers (shared with SystemAudioTapService)

enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
    -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// Reads a fixed-size trivial property (`T` must not contain references).
    static func value<T>(_ objectID: AudioObjectID,
                         _ selector: AudioObjectPropertySelector,
                         default fallback: T) -> T? {
        var propertyAddress = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var result = fallback
        let status = withUnsafeMutablePointer(to: &result) { pointer in
            AudioObjectGetPropertyData(objectID, &propertyAddress, 0, nil, &size,
                                       UnsafeMutableRawPointer(pointer))
        }
        return status == noErr ? result : nil
    }

    static func array<T>(_ objectID: AudioObjectID,
                         _ selector: AudioObjectPropertySelector) -> [T] {
        var propertyAddress = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &propertyAddress, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.size
        var result = [T](unsafeUninitializedCapacity: count) { _, initialized in initialized = count }
        let status = result.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return OSStatus(kAudio_ParamError) }
            return AudioObjectGetPropertyData(objectID, &propertyAddress, 0, nil, &size, base)
        }
        return status == noErr ? result : []
    }

    /// Core Audio hands back CFString properties at +1, so the value is taken
    /// retained rather than bridged in place.
    static func string(_ objectID: AudioObjectID,
                       _ selector: AudioObjectPropertySelector) -> String? {
        var propertyAddress = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &propertyAddress, 0, nil, &size,
                                       UnsafeMutableRawPointer(pointer))
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

// MARK: - Process objects

/// One row of the audio process table.
public struct AudioProcessInfo: Sendable, Equatable, Identifiable {
    public var objectID: AudioObjectID
    public var pid: pid_t
    public var bundleID: String
    /// Stream-open flag, not an audibility signal (FINDINGS 15).
    public var isRunningInput: Bool
    /// Stream-open flag, not an audibility signal (FINDINGS 15).
    public var isRunningOutput: Bool

    public var id: AudioObjectID { objectID }

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String,
                isRunningInput: Bool, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// Enumeration and resolution over `kAudioHardwarePropertyProcessObjectList`.
///
/// Nothing here needs a TCC grant, and nothing here throws: an absent process
/// object is a normal, expected state (FINDINGS 11), not a failure.
public enum AudioProcessRegistry {
    private static let log = Log(.audio)

    // MARK: Enumeration

    /// Every audio process object the system currently knows about.
    public static func allProcesses() -> [AudioProcessInfo] {
        let objectIDs: [AudioObjectID] = CoreAudioProperty.array(
            AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        return objectIDs.compactMap(processInfo(for:))
    }

    /// Reads one process object. Returns nil when the object has already gone away.
    public static func processInfo(for objectID: AudioObjectID) -> AudioProcessInfo? {
        guard objectID != AudioObjectID(kAudioObjectUnknown),
              let pid = CoreAudioProperty.value(objectID, kAudioProcessPropertyPID, default: pid_t(0))
        else { return nil }
        let bundleID = CoreAudioProperty.string(objectID, kAudioProcessPropertyBundleID) ?? ""
        let input = CoreAudioProperty.value(objectID, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) ?? 0
        let output = CoreAudioProperty.value(objectID, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0
        return AudioProcessInfo(objectID: objectID, pid: pid, bundleID: bundleID,
                                isRunningInput: input != 0, isRunningOutput: output != 0)
    }

    /// Translates a PID to its audio process object **at tap time**.
    ///
    /// Returns nil rather than throwing: a silent process simply has no object
    /// yet and may register later (FINDINGS 11).
    public static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var propertyAddress = CoreAudioProperty.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var requestedPID = pid
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &requestedPID) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propertyAddress,
                                       UInt32(MemoryLayout<pid_t>.size), pointer, &size, &objectID)
        }
        guard status == noErr, objectID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return objectID
    }

    /// The audio process object for this process, if it has one. Used to build
    /// the exclusion list for a global tap so Talkie never records itself.
    public static func currentProcessObject() -> AudioObjectID? {
        processObject(forPID: getpid())
    }

    // MARK: Bundle-ID resolution

    /// Live process objects whose bundle ID matches any of `bundleIDSubstrings`.
    ///
    /// Each match is re-translated through its PID so the returned object IDs
    /// are the ones valid *now*, falling back to the enumerated object ID when
    /// translation fails (FINDINGS 11).
    public static func processes(matching bundleIDSubstrings: [String]) -> [AudioProcessInfo] {
        var resolved: [AudioProcessInfo] = []
        for var candidate in filter(allProcesses(), bundleIDSubstrings: bundleIDSubstrings) {
            if let translated = processObject(forPID: candidate.pid) {
                candidate.objectID = translated
            }
            resolved.append(candidate)
        }
        return resolved
    }

    /// Object IDs to hand a `CATapDescription`, resolved at tap time.
    public static func objectIDs(matching bundleIDSubstrings: [String]) -> [AudioObjectID] {
        processes(matching: bundleIDSubstrings).map(\.objectID)
    }

    /// Pure bundle-ID matching: case-insensitive substring, deduplicated by
    /// object ID, ordered by PID then object ID so a rebind comparison is stable.
    ///
    /// An empty substring list matches nothing — a process-scoped tap with no
    /// scope must never silently widen to everything.
    public static func filter(_ processes: [AudioProcessInfo],
                              bundleIDSubstrings: [String]) -> [AudioProcessInfo] {
        let needles = bundleIDSubstrings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !needles.isEmpty else { return [] }

        var seen = Set<AudioObjectID>()
        return processes
            .filter { process in
                guard !process.bundleID.isEmpty else { return false }
                return needles.contains { process.bundleID.localizedCaseInsensitiveContains($0) }
            }
            .sorted { ($0.pid, $0.objectID) < ($1.pid, $1.objectID) }
            .filter { seen.insert($0.objectID).inserted }
    }

    // MARK: Change notification

    /// Watches `kAudioHardwarePropertyProcessObjectList` so a tapped process
    /// exiting or restarting can trigger a rebind. The returned token removes
    /// the listener on `deinit` or `cancel()`.
    public static func observeProcessList(on queue: DispatchQueue,
                                          handler: @escaping () -> Void) -> ObservationToken? {
        var propertyAddress = CoreAudioProperty.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &propertyAddress, queue, listener)
        guard status == noErr else {
            log.warning("Could not observe audio process list", detail: "status \(status)")
            return nil
        }
        return ObservationToken(objectID: AudioObjectID(kAudioObjectSystemObject),
                                selector: kAudioHardwarePropertyProcessObjectList,
                                queue: queue, listener: listener)
    }

    /// Removes a Core Audio property listener block exactly once.
    public final class ObservationToken {
        private let objectID: AudioObjectID
        private let selector: AudioObjectPropertySelector
        private let queue: DispatchQueue
        private var listener: AudioObjectPropertyListenerBlock?

        init(objectID: AudioObjectID, selector: AudioObjectPropertySelector,
             queue: DispatchQueue, listener: @escaping AudioObjectPropertyListenerBlock) {
            self.objectID = objectID
            self.selector = selector
            self.queue = queue
            self.listener = listener
        }

        public func cancel() {
            guard let listener else { return }
            self.listener = nil
            var propertyAddress = CoreAudioProperty.address(selector)
            AudioObjectRemovePropertyListenerBlock(objectID, &propertyAddress, queue, listener)
        }

        deinit { cancel() }
    }
}
#endif
