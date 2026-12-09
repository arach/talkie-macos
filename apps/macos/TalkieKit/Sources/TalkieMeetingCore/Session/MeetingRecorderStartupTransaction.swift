// TLK-039: transactional ordering for the detached recorder's startup.
//
// The lifetime session guard is the authority to touch both the capture files
// and the per-session control socket. Capture must acquire that guard before a
// recorder may unlink/bind the socket; otherwise a rejected duplicate process
// could remove the live owner's endpoint. A later socket failure rolls capture
// all the way back, so it cannot leave an auto-resumable `recording` manifest.

#if os(macOS)
import Foundation

public enum MeetingRecorderStartupTransaction {
    /// Acquires capture ownership before touching the control endpoint. A
    /// capture rejection performs no socket cleanup because that endpoint may
    /// belong to the incumbent. Once capture succeeds, a control-plane failure
    /// cleans up any partially bound socket and then rolls capture back.
    public static func run(startCapture: () throws -> Void,
                           startControl: () throws -> Void,
                           cleanupControl: () -> Void,
                           rollbackCapture: () -> Void) throws {
        try startCapture()
        do {
            try startControl()
        } catch {
            cleanupControl()
            rollbackCapture()
            throw error
        }
    }
}
#endif
