// The recorder's control surface: one unix stream socket, one JSON request
// line per connection, one JSON response line back. Commands are rare
// (status polls, pause/resume, one stop), so a single blocking accept loop on
// a background thread is the whole implementation — no frameworks, no
// concurrency machinery.

import Foundation
import TalkieMeetingCore

private let log = Log(.audio)

final class ControlServer {

    enum ControlServerError: Error, CustomStringConvertible {
        case socketFailed(String)
        var description: String {
            switch self {
            case .socketFailed(let detail): return "control socket failed: \(detail)"
            }
        }
    }

    private let socketURL: URL
    private let handler: (MeetingRecorderRequest) -> MeetingRecorderResponse
    /// Called after the response to a stop/discard command has been written,
    /// so the process can exit with the reply safely delivered.
    private let afterResponse: (MeetingRecorderCommand) -> Void

    private var listenFD: Int32 = -1
    private var thread: Thread?
    /// The directory entry created by this server. Shutdown only removes this
    /// exact inode, so a late callback from an old recorder cannot unlink a
    /// replacement recorder's endpoint at the same path.
    private var boundIdentity: SocketIdentity?

    private struct SocketIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    init(socketURL: URL,
         handler: @escaping (MeetingRecorderRequest) -> MeetingRecorderResponse,
         afterResponse: @escaping (MeetingRecorderCommand) -> Void) {
        self.socketURL = socketURL
        self.handler = handler
        self.afterResponse = afterResponse
    }

    func start() throws {
        try MeetingRecorderFiles.ensureControlSocketDirectory()
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlServerError.socketFailed("socket(): errno \(errno)") }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socketURL.path
        let maxLength = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard path.utf8.count <= maxLength else {
            close(fd)
            throw ControlServerError.socketFailed("path too long: \(path)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: Array(path.utf8))
        }

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            throw ControlServerError.socketFailed("bind(): errno \(errno)")
        }
        guard let identity = Self.socketIdentity(at: socketURL) else {
            close(fd)
            unlink(socketURL.path)
            throw ControlServerError.socketFailed("could not identify bound socket")
        }
        boundIdentity = identity
        // Owner-only: the socket carries stop/discard authority.
        chmod(socketURL.path, 0o600)
        guard listen(fd, 4) == 0 else {
            close(fd)
            throw ControlServerError.socketFailed("listen(): errno \(errno)")
        }

        listenFD = fd
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "to.talkie.recorder.control"
        thread.start()
        self.thread = thread
        log.info("Recorder control socket listening", detail: socketURL.path)
    }

    /// Close the listener and remove the socket file. Safe to call twice.
    func shutdown() {
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        if let boundIdentity,
           Self.socketIdentity(at: socketURL) == boundIdentity {
            unlink(socketURL.path)
        }
        boundIdentity = nil
    }

    private func acceptLoop() {
        while listenFD >= 0 {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else {
                if listenFD < 0 { return }  // shut down
                if errno == EINTR { continue }
                log.warning("Recorder control accept failed", detail: "errno \(errno)")
                return
            }
            serve(client)
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }

        // One request line, capped well above any legitimate command size.
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 65_536, !buffer.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard let newline = buffer.firstIndex(of: 0x0A) else { return }

        let response: MeetingRecorderResponse
        var command: MeetingRecorderCommand?
        do {
            let request = try MeetingRecorderWire.decoder.decode(
                MeetingRecorderRequest.self, from: buffer[..<newline])
            command = request.cmd
            response = handler(request)
        } catch {
            response = MeetingRecorderResponse(ok: false, error: "bad request: \(error)")
        }

        if var data = try? MeetingRecorderWire.encoder.encode(response) {
            data.append(0x0A)
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if n <= 0 { break }
                    offset += n
                }
            }
        }

        if let command { afterResponse(command) }
    }

    private static func socketIdentity(at url: URL) -> SocketIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            return nil
        }
        return SocketIdentity(device: device.uint64Value, inode: inode.uint64Value)
    }
}
